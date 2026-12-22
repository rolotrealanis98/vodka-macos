.globl larp_test_site_5120
larp_test_site_5120:
    push rbx
    sub rsp, 0x20
    mov rbx, rsp
    jmp larp_light_at_5120
    .globl larp_test_resume_5120
larp_test_resume_5120:
    cmp rbx, rsp
    jne 2f
    add rsp, 0x20
    pop rbx
    ret
2:
    ud2
