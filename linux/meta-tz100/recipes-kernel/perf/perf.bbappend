# profiling on the card (perf record -a -g -e cpu-clock): the command alone, without Python, tracing and the TUI
PACKAGECONFIG = "zstd"
# Without bash, which two of its helper scripts want: installed, it takes over /bin/sh, and the card's start runs in
# busybox's shell, which starts faster.
RDEPENDS:${PN}:remove = "bash"
INSANE_SKIP:${PN} += "file-rdeps"
