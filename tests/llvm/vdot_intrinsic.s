	.attribute	4, 16
	.attribute	5, "rv64i2p1_f2p2_d2p2_v1p0_zicsr2p0_zve32f1p0_zve32x1p0_zve64d1p0_zve64f1p0_zve64x1p0_zvl128b1p0_zvl32b1p0_zvl64b1p0_xcievdot1p0"
	.file	"vdot_intrinsic.ll"
	.text
	.globl	run                             # -- Begin function run
	.p2align	2
	.type	run,@function
run:                                    # @run
	.cfi_startproc
# %bb.0:                                # %entry
	lui	a0, %hi(buf_a)
	addi	a0, a0, %lo(buf_a)
	vl1r.v	v8, (a0)
	lui	a0, %hi(buf_b)
	addi	a0, a0, %lo(buf_b)
	vl1r.v	v9, (a0)
	vdot.vv	v8, v8, v9
	lui	a0, %hi(buf_r)
	addi	a0, a0, %lo(buf_r)
	vs1r.v	v8, (a0)
	ret
.Lfunc_end0:
	.size	run, .Lfunc_end0-run
	.cfi_endproc
                                        # -- End function
	.type	buf_a,@object                   # @buf_a
	.data
	.globl	buf_a
	.p2align	4, 0x0
buf_a:
	.ascii	"\001\002\003\004\005\006\007\b\b\007\006\005\004\003\002\001"
	.size	buf_a, 16

	.type	buf_b,@object                   # @buf_b
	.globl	buf_b
	.p2align	4, 0x0
buf_b:
	.ascii	"\b\007\006\005\004\003\002\001\001\002\003\004\005\006\007\b"
	.size	buf_b, 16

	.type	buf_r,@object                   # @buf_r
	.bss
	.globl	buf_r
	.p2align	4, 0x0
buf_r:
	.zero	16
	.size	buf_r, 16

	.section	".note.GNU-stack","",@progbits
