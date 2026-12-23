# Go runner disk evaluation

The shared Go workflows clean up only when less than 64 GiB is free, the budget the
trial below measured. Small CI fixtures use a 32 GiB budget measured for their workload.

Capacity reads retain a five-second timeout and one-second forced-stop allowance.
On Ubuntu 26, they select the supplied `gnutimeout` command so a hung observer's
children cannot keep its captured output open past that deadline. Older runners
continue using their existing `timeout` command. Unknown capacity still retains cleanup.

## Large-consumer experiment

The October 2026 trial ran a pinned KSail revision with Go 1.26.8 and no cache
restoration. All four jobs passed. The retaining race-coverage job used 21.09 GiB
from admission to its lowest sampled headroom. The trial budget rounded twice
that demand plus a 20 GiB reserve up to 64 GiB.
[Trial run](https://github.com/devantler-tech/.github/actions/runs/40722262518)
· [Complete measurements and source identities](https://github.com/devantler-tech/.github/issues/527)

The measurements sampled disk use once per second and include filesystem activity
outside the Go command. The experiment predates the shared workflows' Go temporary
directory routing. Choose a budget from measurements for the current consumer,
runner image and cache configuration.
[Shared workflow observations](go-storage-observation.md)

## Fixture CI comparison

A capacity experiment does not establish whole-CI feedback time. Compare complete native
first-attempt CI graphs for equivalent changed-path workloads at explicit base/head
revisions. An unmerged draft may first set the four tiny-fixture budgets to zero as a
conservative control, then restore their existing 32 GiB values. Finish the control run
before pushing the restored policy, because CI cancels superseded PR runs. Merge only
the restored policy after its own complete current-head validation and review.

Verify equal fixture blobs, called workflow/action implementations, commands, selected
job sets, installed toolchains, runner images and cache restoration outcomes. The intended
fixture budget difference is the variable. A differing cache outcome or runner image
does not support a matched comparison; record the limitation before choosing any repeat.

Report allocated jobs, summed cleanup execution, actual first-step-to-completion job
intervals, workflow creation-to-final-required-gate time and initial launch delay separately.
Creation-to-job-start includes dependency waiting as well as queueing; native timestamps
do not isolate every scheduling delay. Never label that whole interval pure queue time.
Include complete run, attempt and source identities and report an unchanged or slower
end-to-end result honestly. One pair is an observation, not a general causal speedup.

The [completed comparison](https://github.com/devantler-tech/.github/issues/527)
records both native CI graphs and the runner-image differences. The portfolio
burst and downstream deployment-delay criteria remain in
[#475](https://github.com/devantler-tech/.github/issues/475).
