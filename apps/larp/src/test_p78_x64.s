.globl larp_test_p78_target
larp_test_p78_target:
    sete al
    movzx eax, al
    test rsp, 15
    jnz 2f
    mov r11, qword ptr [rip + {obs_ptr}]
    mov [r11 + 0x00], rax
    mov rcx, [rsp + 0xf0]
    mov [r11 + 0x08], rcx
    mov rcx, [rsp + 0x2e8]
    mov [r11 + 0x10], rcx
    mov ecx, [rsp + 0x2e4]
    mov [r11 + 0x18], rcx
    mov rcx, [rsp + 0x1d8]
    mov [r11 + 0x20], rcx
    mov ecx, [rsp + 0x1d4]
    mov [r11 + 0x28], rcx
    mov rcx, [rsp + 0x0c0]
    mov [r11 + 0x30], rcx
    mov ecx, [rsp + 0x0bc]
    mov [r11 + 0x38], rcx
    mov rcx, [rsp + 0x478]
    mov [r11 + 0x40], rcx
    mov ecx, [rsp + 0x474]
    mov [r11 + 0x48], rcx
    # Clobber callee-saved GPRs to prove the 0x828 epilog restores them all.
    xor rbx, rbx
    xor rbp, rbp
    xor rdi, rdi
    xor rsi, rsi
    xor r12, r12
    xor r13, r13
    xor r14, r14
    xor r15, r15
    # Exact retail 0x16f2a99..0x16f2b09 epilog.
    movaps xmm6, [rsp + 0x780]
    movaps xmm7, [rsp + 0x790]
    movaps xmm8, [rsp + 0x7a0]
    movaps xmm9, [rsp + 0x7b0]
    movaps xmm10, [rsp + 0x7c0]
    movaps xmm11, [rsp + 0x7d0]
    movaps xmm12, [rsp + 0x7e0]
    movaps xmm13, [rsp + 0x7f0]
    movaps xmm14, [rsp + 0x800]
    movaps xmm15, [rsp + 0x810]
    add rsp, 0x828
    pop rbx
    pop rbp
    pop rdi
    pop rsi
    pop r12
    pop r13
    pop r14
    pop r15
    vzeroupper
    ret
2:
    ud2
