# SPDX-License-Identifier: GPL-2.0
# The CPU hang of the Titanium's hardened VexRiscv cores (CPU_HANG.md) in plain assembly: RV32, no ecall, no csr, no firmware.
#
#	void hang_N(u32 *buffer, u32 *timer, u32 high, u32 low, u32 round, u32 *after);
#	            a0           a1          a2        a3       a4         a5
#	buffer  512 bytes of ordinary (cached) memory, on a cache line
#	timer   this core's timer compare register in the CLINT (uncached): 0xf8b04000 + 8 * hart
#	after   a word in another cache line: `round` is stored there after the fence. A core that hangs never does it.
# Call it over and over, with a time some ms ahead, the interrupts off.
#
# hang_0 is the order of loads and stores in OpenSBI 1.7's set_timer call, from the trap's entry to its return: it stopped
# three of three cores after 2 to 137 rounds (tz_pat pat=11). The others leave parts of it out, to find the least that does it.
# Assembled into tz_pat.ko: pat=14 how=N. Only the assembler's own directives here, no C preprocessor.

	.macro	stores first, count		# cached stores to the buffer
	.set	i, \first
	.rept	\count
	sw	a4, 4*i(a0)
	.set	i, i + 1
	.endr
	.endm

	.macro	loads first, count		# cached loads from it
	.set	i, \first
	.rept	\count
	lw	t0, 4*i(a0)
	.set	i, i + 1
	.endr
	.endm

	.macro	timer3				# the three uncached stores, as the firmware does them
	li	t1, -1
	sw	t1, 0(a1)
	sw	a2, 4(a1)
	sw	a3, 0(a1)
	.endm

	.macro	timer1				# one of them
	sw	a3, 0(a1)
	.endm

	.macro	finish				# where a core stands: this fence waits for all earlier stores, for good
	fence	w, w
	sw	a4, 0(a5)
	ret
	.endm

	.macro	begin n
	.balign	64
	.globl	hang_\n
hang_\n:
	.endm

	.pushsection .text

	begin	0				# the whole of it
	stores	0, 40				# the trap: the registers
	loads	35, 1
	stores	40, 5
	loads	16, 2
	stores	45, 5				# the nested functions: their frames
	loads	10, 2
	stores	50, 6
	loads	54, 2
	stores	56, 2
	loads	5, 1
	stores	58, 2
	timer3					# the timer
	loads	58, 2				# and back
	loads	56, 2
	loads	50, 4
	loads	48, 2
	loads	45, 3
	loads	41, 2
	loads	36, 4
	loads	0, 34
	finish

	begin	1				# no loads before the timer
	stores	0, 60
	timer3
	loads	56, 4
	loads	0, 50
	finish

	begin	2				# no loads after it
	stores	0, 40
	loads	35, 1
	stores	40, 5
	loads	16, 2
	stores	45, 5
	loads	10, 2
	stores	50, 6
	loads	54, 2
	stores	56, 2
	loads	5, 1
	stores	58, 2
	timer3
	finish

	begin	3				# no loads at all
	stores	0, 60
	timer3
	finish

	begin	4				# as 1, few loads
	stores	0, 60
	timer3
	loads	58, 2
	finish

	begin	5				# as 4, one store to the timer
	stores	0, 60
	timer1
	loads	58, 2
	finish

	begin	6				# a function's frame only
	stores	0, 2
	timer3
	loads	0, 2
	finish

	begin	7				# the same with one store to the timer
	stores	0, 2
	timer1
	loads	0, 2
	finish

	begin	8				# one of each
	stores	0, 1
	timer1
	loads	0, 1
	finish

	begin	9				# stores and loads in turn, then the timer
	stores	0, 2
	loads	0, 2
	stores	2, 2
	loads	2, 2
	stores	4, 2
	timer3
	loads	4, 2
	finish

	# how many ordinary stores it takes before one store to the device: hang_10 to hang_19
	.macro	before n, count
	begin	\n
	stores	0, \count
	timer1
	finish
	.endm
	before	10, 32
	before	11, 48
	before	12, 56
	before	13, 60
	before	14, 62
	before	15, 64
	before	16, 66
	before	17, 72
	before	18, 96
	before	19, 128

	# the device first, then the ordinary stores: hang_20 to hang_22
	.macro	behind n, count
	begin	\n
	timer1
	stores	0, \count
	finish
	.endm
	behind	20, 32
	behind	21, 64
	behind	22, 128

	begin	23				# no device at all
	stores	0, 128
	finish

	begin	24				# hang_15 with a light fence before the device: as writel does it
	stores	0, 64
	fence	w, o
	timer1
	finish

	begin	25				# hang_19 with it
	stores	0, 128
	fence	w, o
	timer1
	finish

	.popsection
