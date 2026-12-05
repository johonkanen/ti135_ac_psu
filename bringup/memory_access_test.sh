# The FPGA logic's memory access (fpga/source/axi_master, registers 1380..) tried on the card: words written
# through the FPGA's AXI master read back by it and by Linux, and the other way; accesses outside the master's
# window must fail. Run on the card as root:  bringup/card.sh "$(cat bringup/memory_access_test.sh)"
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
