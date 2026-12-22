.globl larp_test_site_vp
larp_test_site_vp:
    push rbx
    sub rsp, 0xa0
    mov rbx, rdx
    mov [rsp + 0x98], rcx
    call larp_light_vp
    mov rdx, [rsp + 0x98]
    mov [rbx], rdx
    add rsp, 0xa0
    pop rbx
    ret
