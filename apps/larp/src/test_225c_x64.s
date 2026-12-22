.globl larp_test_site_225c
larp_test_site_225c:
    push rbx
    sub rsp, 0x20
    mov rbx, rsp
    jmp larp_p78_at_225c
    .globl larp_test_resume_2261
larp_test_resume_2261:
    cmp rbx, rsp
    jne 2f
    mov eax, 100
    add rsp, 0x20
    pop rbx
    ret
    .globl larp_test_epilog_225c
larp_test_epilog_225c:
    cmp rbx, rsp
    jne 2f
    mov eax, 200
    add rsp, 0x20
    pop rbx
    ret
2:
    ud2
