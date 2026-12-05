# The FPGA logic's memory access (fpga/source/axi_master, registers 1380..) tried on the card: words written
# through the FPGA's AXI master read back by it and by Linux, and the other way; accesses outside the master's
# window must fail. Then blocks (bursts of up to 256 beats of 16 bytes): a page of a counting pattern written by
# the FPGA and read by Linux, the same checked by an FPGA block read, a pattern written by Linux checked by the
# FPGA, and the blocks the master must refuse. Run on the card as root:
#     bringup/card.sh "$(cat bringup/memory_access_test.sh)"
# The address is in the middle of psud's capture ring (512 MB at 0x1f400000): not while a capture is wanted.
B=0xe8101590   # register 1380
r() { devmem $(printf 0x%x $((B + 4*$1))); }
w() { devmem $(printf 0x%x $((B + 4*$1))) 32 $2; }
echo "capabilities $(devmem 0xe81014e0)"
A=0x2f400000
echo "status before: $(r 2)"
i=0; for v in 0x11112222 0x33334444 0x55556666 0x77778888; do w 0 $(printf 0x%x $((A + 4*i))); w 1 $v; w 2 1; i=$((i+1)); done
echo "status after 4 writes: $(r 2)"
i=0; for v in 0 1 2 3; do w 0 $(printf 0x%x $((A + 4*i))); w 2 2; echo "FPGA reads $(printf 0x%x $((A + 4*i))): $(r 3)   Linux reads: $(devmem $(printf 0x%x $((A + 4*i))))"; i=$((i+1)); done
devmem 0x2f400010 32 0xcafe0001
w 0 0x2f400010; w 2 2; echo "Linux wrote 0xcafe0001, FPGA reads: $(r 3)  status $(r 2)"
w 0 0x00100000; w 1 0xdeadbeef; w 2 1; echo "write outside the window: status $(r 2)"
w 0 0x1ee00000; w 2 2; echo "read just below the window: status $(r 2)"
w 0 0x2f400004; w 2 2; echo "and a good read again: $(r 3) status $(r 2)"

# blocks: block <address> <beats> <pattern's first word> <1 write | 2 read and check>; the status after it
# (bit 0 under way, bit 1 failed, bit 2 words differ, bits 31..16 blocks finished)
block() { w 4 $1; w 5 $2; w 6 $3; w 7 $4; s=$(r 7); while [ $(( s & 1 )) = 1 ]; do s=$(r 7); done; echo $s; }
# Linux's check of a block in the memory: the words that differ from the pattern
linux_check() { n=0; i=0; while [ $i -lt $(( $2 * 4 )) ]; do
    v=$(devmem $(printf 0x%x $(( $1 + 4*i )))); [ $(( v )) = $(( ($3 + i) & 0xffffffff )) ] || n=$((n+1)); i=$((i+1)); done; echo $n; }
P=0x2f401000
echo "block write, a page (256 beats) at $P: status $(block $P 256 0x50000000 1), $(r 9) clocks"
echo "  Linux reads it, words differing: $(linux_check $P 256 0x50000000)"
echo "block read and check of it: status $(block $P 256 0x50000000 2), $(r 8) words differ, $(r 9) clocks"
echo "the same against another pattern: status $(block $P 256 0x50000001 2), $(r 8) words differ (1024 expected)"
i=0; while [ $i -lt 64 ]; do devmem $(printf 0x%x $(( P + 0xf00 + 4*i ))) 32 $(printf 0x%x $(( 0x60000000 + i ))); i=$((i+1)); done
echo "Linux wrote 16 beats at the page's end, FPGA block read: status $(block $((P + 0xf00)) 16 0x60000000 2), $(r 8) words differ"
echo "a block across a page: status $(block $((P + 0xf80)) 16 0 1) (bit 1 expected)"
echo "a block outside the window: status $(block 0x00100000 16 0 2) (bit 1 expected)"
echo "257 beats: status $(block $P 257 0 2) (bit 1 expected)"
echo "and a good block again, the page but Linux's 16 beats: status $(block $P 240 0x50000000 2), $(r 8) words differ"
