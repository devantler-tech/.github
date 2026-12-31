// Command tolerate-unavailable-sites verifies reachable HTML fragments during retries.
package main

import (
	"bytes"
	"io"
	"mime"
	"net/http"
	"strings"
	"unicode/utf8"

	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
	"golang.org/x/net/html/charset"
)

// Bound each of the concurrent retries before parsing untrusted HTML.
const maxFragmentBody = 1 << 20

func provesFragment(response *http.Response, fragment string) bool {
	if response.StatusCode != http.StatusOK || fragment == "" || strings.Contains(fragment, ":~:") ||
		!utf8.ValidString(fragment) || !keepsRequestedFragment(response.Request) {
		return false
	}

	contentTypes := response.Header.Values("Content-Type")
	if len(contentTypes) != 1 || !readableHTML(contentTypes[0]) {
		return false
	}
	encodings := response.Header.Values("Content-Encoding")
	if len(encodings) > 1 || (len(encodings) == 1 && !strings.EqualFold(encodings[0], "identity")) {
		return false
	}
	if response.Header.Get("Content-Range") != "" || response.ContentLength > maxFragmentBody {
		return false
	}
	// An unframed HTTP/1 body can end on a dropped connection without a read error.
	if response.ProtoMajor == 1 && response.ContentLength < 0 && len(response.TransferEncoding) == 0 && !response.Uncompressed {
		return false
	}

	body, err := io.ReadAll(io.LimitReader(response.Body, maxFragmentBody+1))
	if err != nil || len(body) > maxFragmentBody ||
		(response.ContentLength >= 0 && int64(len(body)) != response.ContentLength) || !utf8.Valid(body) {
		return false
	}

	_, encoding, _ := charset.DetermineEncoding(body, contentTypes[0])
	// ASCII bytes have the same meaning in HTML's default encoding and UTF-8.
	if encoding != "utf-8" && (encoding != "windows-1252" || utf8.RuneCount(body) != len(body)) {
		return false
	}
	body = bytes.TrimPrefix(body, []byte{0xef, 0xbb, 0xbf})
	document, err := html.Parse(bytes.NewReader(body))
	return err == nil && hasFragment(document, fragment)
}

func readableHTML(contentType string) bool {
	mediaType, params, err := mime.ParseMediaType(contentType)
	if err != nil || mediaType != "text/html" {
		return false
	}
	label, declared := params["charset"]
	if !declared {
		return true
	}
	_, encoding := charset.Lookup(label)
	return encoding == "utf-8" || encoding == "windows-1252"
}

// A Location without a fragment inherits the original fragment in a browser.
// Leave explicit replacements unchecked, including an explicit empty fragment.
func keepsRequestedFragment(request *http.Request) bool {
	for request != nil && request.Response != nil {
		previous := request.Response
		locations := previous.Header.Values("Location")
		if len(locations) != 1 || strings.Contains(locations[0], "#") {
			return false
		}
		request = previous.Request
	}
	return request != nil
}

func hasFragment(node *html.Node, fragment string) bool {
	if node.Type == html.ElementNode {
		if node.Namespace == "" && node.DataAtom == atom.Template {
			return false
		}
		if fragmentAttribute(node, "id") == fragment ||
			(node.Namespace == "" && node.DataAtom == atom.A && fragmentAttribute(node, "name") == fragment) {
			return true
		}
	}
	for child := range node.ChildNodes() {
		if hasFragment(child, fragment) {
			return true
		}
	}
	return false
}

func fragmentAttribute(node *html.Node, key string) string {
	for _, attribute := range node.Attr {
		if attribute.Namespace == "" && attribute.Key == key {
			return attribute.Val
		}
	}
	return ""
}
