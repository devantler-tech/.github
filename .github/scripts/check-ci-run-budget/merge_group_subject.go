// Package main identifies the change that a merge-group run validates.
package main

import (
	"context"
	"fmt"
	"strings"
	"time"
)

const mergeQueueQuery = `query($owner: String!, $name: String!, $branch: String!, $cursor: String) {
  repository(owner: $owner, name: $name) {
    nameWithOwner
    databaseId
    mergeQueue(branch: $branch) {
      id
      entries(first: 50, after: $cursor) {
        totalCount
        pageInfo { endCursor hasNextPage }
        nodes {
          id position state enqueuedAt
          baseCommit { oid }
          headCommit { oid }
          pullRequest { number state isDraft headRefOid baseRefName }
        }
      }
    }
  }
}`

type mergeGroupOptions struct {
	statusOptions
	prHead string
}

type mergeGroupIdentity struct {
	QueueID     string `json:"queue_id"`
	EntryID     string `json:"entry_id"`
	Position    uint64 `json:"position"`
	EnqueuedAt  string `json:"enqueued_at"`
	PullHead    string `json:"pull_request_head_sha"`
	GroupBase   string `json:"integration_base_sha"`
	GroupBranch string `json:"integration_branch"`
}

type mergeQueueCommit struct {
	OID string `json:"oid"`
}

type mergeQueueEntry struct {
	ID         string            `json:"id"`
	Position   uint64            `json:"position"`
	State      string            `json:"state"`
	EnqueuedAt string            `json:"enqueuedAt"`
	Base       *mergeQueueCommit `json:"baseCommit"`
	Head       *mergeQueueCommit `json:"headCommit"`
	Pull       *struct {
		Number uint64 `json:"number"`
		State  string `json:"state"`
		Draft  *bool  `json:"isDraft"`
		Head   string `json:"headRefOid"`
		Branch string `json:"baseRefName"`
	} `json:"pullRequest"`
}

type mergeQueuePage struct {
	ID      string
	Total   *uint64
	Nodes   []mergeQueueEntry
	HasNext *bool
	Cursor  string
}

type mergeQueueReader interface {
	readMergeQueue(context.Context, policyOptions, uint64, string) (mergeQueuePage, error)
}

func (a commandAPI) readMergeQueue(ctx context.Context, o policyOptions, repoID uint64, cursor string) (mergeQueuePage, error) {
	owner, name, _ := strings.Cut(o.repository, "/")
	var data struct {
		Repository *struct {
			Name  string `json:"nameWithOwner"`
			ID    uint64 `json:"databaseId"`
			Queue *struct {
				ID      string `json:"id"`
				Entries *struct {
					Total *uint64           `json:"totalCount"`
					Nodes []mergeQueueEntry `json:"nodes"`
					Page  struct {
						HasNext *bool  `json:"hasNextPage"`
						Cursor  string `json:"endCursor"`
					} `json:"pageInfo"`
				} `json:"entries"`
			} `json:"mergeQueue"`
		} `json:"repository"`
	}
	vars := []string{"owner=" + owner, "name=" + name, "branch=" + o.branch}
	if cursor != "" {
		vars = append(vars, "cursor="+cursor)
	}
	err := a.readGraphQL(ctx, &data, mergeQueueQuery, vars...)
	if err != nil || data.Repository == nil || data.Repository.ID != repoID ||
		data.Repository.Name != o.repository || data.Repository.Queue == nil || data.Repository.Queue.Entries == nil {
		return mergeQueuePage{}, fmt.Errorf("unavailable merge queue")
	}
	q := data.Repository.Queue
	return mergeQueuePage{ID: q.ID, Total: q.Entries.Total, Nodes: q.Entries.Nodes,
		HasNext: q.Entries.Page.HasNext, Cursor: q.Entries.Page.Cursor}, nil
}

// readMergeGroup binds a built queue entry to the current protected commit.
// Entries ahead of it must form an unbroken prefix, even when their PR bases
// differ from the protected tip.
func readMergeGroup(ctx context.Context, api reader, o mergeGroupOptions, repoID uint64, now time.Time) (mergeGroupIdentity, bool) {
	var zero mergeGroupIdentity
	queue, supported := api.(mergeQueueReader)
	if !supported {
		return zero, false
	}
	var position, total uint64
	var queueID, cursor string
	previous := o.baseSHA
	entries, pulls, commits, cursors := map[string]bool{}, map[uint64]bool{}, map[string]bool{o.baseSHA: true}, map[string]bool{}
	for page := 0; page < 20; page++ {
		data, err := queue.readMergeQueue(ctx, o.policyOptions, repoID, cursor)
		if err != nil || data.Total == nil || data.HasNext == nil || data.Nodes == nil ||
			!nodeIDPattern.MatchString(data.ID) {
			return zero, false
		}
		if page == 0 {
			total, queueID = *data.Total, data.ID
		}
		if *data.Total != total || data.ID != queueID || total < position ||
			uint64(len(data.Nodes)) != min(50, total-position) ||
			*data.HasNext != (total-position > uint64(len(data.Nodes))) {
			return zero, false
		}
		for _, entry := range data.Nodes {
			position++
			enqueued, err := time.Parse(time.RFC3339Nano, entry.EnqueuedAt)
			if entry.Position != position || !nodeIDPattern.MatchString(entry.ID) || entries[entry.ID] ||
				entry.Pull == nil || entry.Pull.Number == 0 || pulls[entry.Pull.Number] ||
				entry.Pull.Branch != o.branch || entry.Pull.State != "OPEN" || entry.Pull.Draft == nil || *entry.Pull.Draft ||
				!shaPattern.MatchString(entry.Pull.Head) || err != nil || enqueued.Year() < 2008 || enqueued.After(now.Add(5*time.Second)) ||
				entry.Base == nil || entry.Base.OID != previous || entry.Head == nil ||
				!shaPattern.MatchString(entry.Head.OID) || commits[entry.Head.OID] {
				return zero, false
			}
			switch entry.State {
			case "AWAITING_CHECKS", "MERGEABLE", "LOCKED":
			default:
				return zero, false
			}
			if entry.Pull.Number == o.pullRequest {
				if entry.Pull.Head != o.prHead || entry.Head.OID != o.head {
					return zero, false
				}
				branch := fmt.Sprintf("gh-readonly-queue/%s/pr-%d-%s", o.branch, entry.Pull.Number, entry.Base.OID)
				if !verifyMergeGroupRef(ctx, api, o, branch) ||
					(entry.Base.OID != o.baseSHA && !isWorkflowAncestor(ctx, api, o.repository, entry.Base.OID, o.head)) {
					return zero, false
				}
				return mergeGroupIdentity{QueueID: queueID, EntryID: entry.ID, Position: position,
					EnqueuedAt: entry.EnqueuedAt, PullHead: o.prHead, GroupBase: entry.Base.OID, GroupBranch: branch}, true
			}
			entries[entry.ID], pulls[entry.Pull.Number], commits[entry.Head.OID] = true, true, true
			previous = entry.Head.OID
		}
		if !*data.HasNext || !nodeIDPattern.MatchString(data.Cursor) || cursors[data.Cursor] {
			return zero, false
		}
		cursor, cursors[data.Cursor] = data.Cursor, true
	}
	return zero, false
}

func verifyMergeGroupRef(ctx context.Context, api reader, o mergeGroupOptions, branch string) bool {
	var ref struct {
		Ref    string `json:"ref"`
		Object struct {
			Type string `json:"type"`
			SHA  string `json:"sha"`
		} `json:"object"`
	}
	path := fmt.Sprintf("repos/%s/git/ref/heads/%s", o.repository, branch)
	return readJSON(ctx, api, path, &ref) == nil && ref.Ref == "refs/heads/"+branch &&
		ref.Object.Type == "commit" && ref.Object.SHA == o.head &&
		isWorkflowAncestor(ctx, api, o.repository, o.baseSHA, o.head)
}
