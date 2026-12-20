// The entries of by_hash::LOCAL_WAVE_BODY. Only matching program keys include this data.
// motixo PR #1850 via recompdev/tequila 49973e7 (GPL-3.0).
// Only the shadow sampling body is wave-local. Mirror the uniform spills
// into lanes 0 and 1 of each half. The reductions and atomics after the
// join still need both halves of the console wave.
&[
    (0x0a5ecfee6b79e13b, &[(0x1138, 0x7040)]), // CS_GenerateShadowMasks_HairOnly
    (0xbc76_c37f_9fa3_672b, &[(0x1108, 0x7010)]), // CS_GenerateShadowMasks
    (0x12b0_005a_30bc_18a9, &[(0x12a0, 0x6fb0)]), // CS_GenerateShadowMasks_Raytraced
    // Both shadow-sampling bodies (around the wave-wide reduction/atomic/LDS epilogue at 0x4b88..0x514c / 0x4b58..0x511c).
    (0x888a_f37a_584a_cf98, &[(0x1268, 0x4b88), (0x5150, 0x725c)]), // CS_GenerateShadowMasksHairOnly_SampleHairScreenSpace
    (0x2889_c213_28c6_9e58, &[(0x1238, 0x4b58), (0x5120, 0x722c)]), // CS_GenerateShadowMasks_SampleHairScreenSpace
]
