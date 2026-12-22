.globl larp_p78_part_b_run
larp_p78_part_b_run:
    push r15
    push r14
    push r13
    push r12
    push rsi
    push rdi
    push rbp
    push rbx
    sub rsp, 0x828
    movaps [rsp + 0x810], xmm15
    movaps [rsp + 0x800], xmm14
    movaps [rsp + 0x7f0], xmm13
    movaps [rsp + 0x7e0], xmm12
    movaps [rsp + 0x7d0], xmm11
    movaps [rsp + 0x7c0], xmm10
    movaps [rsp + 0x7b0], xmm9
    movaps [rsp + 0x7a0], xmm8
    movaps [rsp + 0x790], xmm7
    movaps [rsp + 0x780], xmm6
    mov [rsp + 0xf0], rcx
    mov rax, [rdx + 0x00]
    mov [rsp + 0x2e8], rax
    mov eax, [rdx + 0x08]
    mov [rsp + 0x2e4], eax
    mov rax, [rdx + 0x10]
    mov [rsp + 0x1d8], rax
    mov eax, [rdx + 0x18]
    mov [rsp + 0x1d4], eax
    mov rax, [rdx + 0x20]
    mov [rsp + 0x0c0], rax
    mov eax, [rdx + 0x28]
    mov [rsp + 0x0bc], eax
    mov rax, [rdx + 0x30]
    mov [rsp + 0x478], rax
    mov eax, [rdx + 0x38]
    mov [rsp + 0x474], eax
    vzeroupper
    mov r10, qword ptr [rip + {p78_base}]
    cmp byte ptr [r10 + 0x0840D8B2], 1
    jmp r8

    .globl larp_p78_after_stage1
larp_p78_after_stage1:
    push rax
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    sub rsp, 0x88
    vzeroupper
    movups [rsp + 0x20], xmm0
    movups [rsp + 0x30], xmm1
    movups [rsp + 0x40], xmm2
    movups [rsp + 0x50], xmm3
    movups [rsp + 0x60], xmm4
    movups [rsp + 0x70], xmm5
    lea rcx, [rsp + 0xc0]
    call {on_after_stage1}
    movups xmm0, [rsp + 0x20]
    movups xmm1, [rsp + 0x30]
    movups xmm2, [rsp + 0x40]
    movups xmm3, [rsp + 0x50]
    movups xmm4, [rsp + 0x60]
    movups xmm5, [rsp + 0x70]
    add rsp, 0x88
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rax
    mov rdi, qword ptr [rip + {p78_base}]
    mov edi, dword ptr [rdi + 0x0840634C]
    jmp qword ptr [rip + {resume_0865}]

    .globl larp_p78_after_stage2
larp_p78_after_stage2:
    push rax
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    sub rsp, 0x88
    vzeroupper
    movups [rsp + 0x20], xmm0
    movups [rsp + 0x30], xmm1
    movups [rsp + 0x40], xmm2
    movups [rsp + 0x50], xmm3
    movups [rsp + 0x60], xmm4
    movups [rsp + 0x70], xmm5
    call {on_after_stage2}
    movups xmm0, [rsp + 0x20]
    movups xmm1, [rsp + 0x30]
    movups xmm2, [rsp + 0x40]
    movups xmm3, [rsp + 0x50]
    movups xmm4, [rsp + 0x60]
    movups xmm5, [rsp + 0x70]
    add rsp, 0x88
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rax
    mov rdi, qword ptr [rip + {p78_base}]
    mov rdi, qword ptr [rdi + 0x0840DC78]
    jmp qword ptr [rip + {resume_1d1d}]

    .globl larp_p78_at_1f86
larp_p78_at_1f86:
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    sub rsp, 0x80
    vzeroupper
    movups [rsp + 0x20], xmm0
    movups [rsp + 0x30], xmm1
    movups [rsp + 0x40], xmm2
    movups [rsp + 0x50], xmm3
    movups [rsp + 0x60], xmm4
    movups [rsp + 0x70], xmm5
    call {on_at_1f86}
    movups xmm0, [rsp + 0x20]
    movups xmm1, [rsp + 0x30]
    movups xmm2, [rsp + 0x40]
    movups xmm3, [rsp + 0x50]
    movups xmm4, [rsp + 0x60]
    movups xmm5, [rsp + 0x70]
    add rsp, 0x80
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    test rax, rax
    jnz 1f
    mov rax, qword ptr [rip + {p78_base}]
    cmp byte ptr [rax + 0x0840D8B2], 1
    jmp qword ptr [rip + {resume_1f8d}]
1:
    jmp rax

    .globl larp_p78_at_225c
larp_p78_at_225c:
    call qword ptr [rip + {bfaea0_target}]
    sub rsp, 0x20
    call {on_after_bfaea0}
    add rsp, 0x20
    test rax, rax
    jnz 1f
    jmp qword ptr [rip + {resume_2261}]
1:
    jmp rax
