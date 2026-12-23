# Rust's libc has SYS_futex = 98 for glibc on riscv32, a call 32 bit RISC-V Linux never had: it has only the one with
# 64 bit time, futex_time64 (422). With 98 every wait of the standard library's locks and thread parking returns
# ENOSYS at once and the thread spins: psud kept all four CPUs busy on an idle card. OpenEmbedded's patch
# (0001-riscv32-Define-plain-syscalls-as-their-time64-varian.patch) corrects musl's file only; this is the same for
# glibc's (time_t is 64 bits there already). libc 0.2.191 has it right: this can go when Rust's library has that one.
# Cargo checks the vendored files' checksums, so the changed file's goes into the list.
tz100_futex_time64 () {
	version=$(sed -n '/^name = "libc"$/{n;s/^version = "\(.*\)"$/\1/p}' ${RUSTSRC}/library/Cargo.lock)
	crate=${RUSTSRC}/vendor/libc-$version
	file=src/unix/linux_like/linux/gnu/b32/riscv32/mod.rs
	if ! grep -q '^pub const SYS_futex: c_long = 98;$' $crate/$file; then
		bbfatal "libc $version has no SYS_futex = 98 for riscv32 with glibc: see whether libstd-rs_%.bbappend is still needed"
	fi
	before=$(sha256sum $crate/$file | cut -d' ' -f1)
	sed -i 's/^pub const SYS_futex: c_long = 98;$/pub const SYS_futex: c_long = 422; \/\/ futex_time64/' $crate/$file
	after=$(sha256sum $crate/$file | cut -d' ' -f1)
	grep -q "\"$file\":\"$before\"" $crate/.cargo-checksum.json || bbfatal "$file is not in libc $version's checksums"
	sed -i "s,\"$file\":\"$before\",\"$file\":\"$after\"," $crate/.cargo-checksum.json
}
do_patch[postfuncs] += "tz100_futex_time64"
