.model small                                                                                                                                                                                                                                                                                                                                       
.stack 100h

.data
    title_txt db 'MINI MULTI-TASKING OS (8086)$'
    t1_lbl    db 'Task 1 (Counter) : $'
    t2_lbl    db 'Task 2 (Spinner) : $'
    t3_lbl    db 'Task 3 (Keyboard): $'
    foot_txt  db 'Press ESC to exit step 3...$'

    counter_val dw 0
    spin_chars  db '|', '/', '-', '\\'
    spin_idx    dw 0
    last_key    db ' '

    dash_phase db 0

.code
main proc
    mov ax, @data
    mov ds, ax
      
    call print_static_ui

    ; Phase 1: progressively draw the purple border
    call draw_os_box

os_loop:
    ; Execute the three cooperative tasks
    call task_counter
    call task_spinner
    call task_keyboard

    ; Exit only when ESC was received by the keyboard task
    cmp last_key, 1bh
    je exit_os

    ; Phase 2: move  the horizontal dashed border pattern
    call delay_tick
    inc dash_phase
    and dash_phase, 03h
    call draw_dashed_border

    jmp os_loop

exit_os:
  
    call clear_screen
    mov ax, 4c00h
    int 21h
main endp

task_counter proc
    push ax
    push dx

    inc counter_val
    mov ax, counter_val
    mov dh, 5
    mov dl, 30
    call print_hex_at

    pop dx
    pop ax
    ret
task_counter endp

task_spinner proc
    push ax
    push bx
    push dx
    push di
    push es

    mov bx, spin_idx
    and bx, 0003h           ; Keep index in range 0..3
    mov al, spin_chars[bx]

    inc spin_idx

    mov dh, 7
    mov dl, 30
    call calc_offset

    mov bx, 0b800h
    mov es, bx
    mov ah, 1eh             ; Bright yellow on blue
    mov es:[di], ax

    pop es
    pop di
    pop dx
    pop bx
    pop ax
    ret
task_spinner endp

task_keyboard proc
    push ax
    push bx
    push dx
    push di
    push es

    mov ah, 01h             ; Check if keystroke is available
    int 16h
    jz show_last_key        ; ZF=1 means no key waiting

    mov ah, 00h             ; Read keystroke (AL = ASCII)
    int 16h
    mov last_key, al

show_last_key:
    mov dh, 9
    mov dl, 30
    call calc_offset

    mov bx, 0b800h
    mov es, bx
    mov al, last_key
    cmp al, 1bh             ; Avoid printing raw ESC control char
    jne write_key_char
    
    
write_key_char:
    mov ah, 1fh             ; Bright white on blue
    mov es:[di], ax

    pop es
    pop di
    pop dx
    pop bx
    pop ax
    ret
task_keyboard endp

; ----------------------------------------------------------
; Step 3: Print 16-bit AX as four hexadecimal digits.
; ----------------------------------------------------------
print_hex_at proc
    push ax
    push bx
    push cx
    push dx
    push di
    push es

    push ax
    call calc_offset

    mov ax, 0B800h
    mov es, ax

    pop dx

    mov cx, 4

hex_loop:
    rol dx, 4

    mov bx, dx
    and bx, 000fh

    cmp bl, 9
    jbe hex_is_digit
    add bl, 55
    jmp hex_write

hex_is_digit:
    add bl, 48

hex_write:
    mov al, bl
    mov ah, 1fh
    mov es:[di], ax

    add di, 2
    loop hex_loop

    pop es
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    ret
print_hex_at endp

; ----------------------------------------------------------
; Clear 80x25 text screen directly via video memory 0B800h
; ----------------------------------------------------------
clear_screen proc
    push ax
    push cx
    push di
    push es

    mov ax, 0b800h
    mov es, ax
    xor di, di
    mov cx, 2000
    mov ax, 0720h

clr_loop:
    mov es:[di], ax
    add di, 2
    loop clr_loop

    pop es
    pop di
    pop cx
    pop ax
    ret
clear_screen endp

; ----------------------------------------------------------
; Compute video offset DI = (DH * 160) + (DL * 2)
; Input:  DH = Row (0..24), DL = Col (0..79)
; Output: DI = Byte offset inside segment 0B800h
; ----------------------------------------------------------
calc_offset proc
    push ax
    push bx
    push cx
    push dx

    ; MUL overwrites DX, so preserve the column first
    mov cl, dl

    mov al, dh
    xor ah, ah
    mov bx, 160
    mul bx

    xor bh, bh
    mov bl, cl
    shl bx, 1

    add ax, bx
    mov di, ax

    pop dx
    pop cx
    pop bx
    pop ax
    ret
calc_offset endp

; ----------------------------------------------------------
; Draw frame from Row 2..12 and Col 5..45
; ----------------------------------------------------------
draw_os_box proc
    call draw_solid_border
    ret
draw_os_box endp

; ----------------------------------------------------------
; ----------------------------------------------------------
; Draw the complete purple border one character at a time.
; The order is clockwise: top, right, bottom, left.
; ----------------------------------------------------------
draw_solid_border proc
    push ax
    push bx
    push cx
    push dx
    push si

    mov bh, 1dh                 ; Purple / bright magenta on blue background

    ; Top-left corner
    mov dh, 2
    mov dl, 5
    mov al, 218
    call put_border_char
    call border_step_delay

    ; Top edge: left to right
    mov cx, 39
    mov dl, 6
    mov dh, 2
    mov al, 196
solid_top_loop:
    call put_border_char
    call border_step_delay
    inc dl
    loop solid_top_loop

    ; Top-right corner
    mov dh, 2
    mov dl, 45
    mov al, 191
    call put_border_char
    call border_step_delay

    ; Right edge: top to bottom
    mov cx, 9
    mov dh, 3
    mov dl, 45
    mov al, 179
solid_right_loop:
    call put_border_char
    call border_step_delay
    inc dh
    loop solid_right_loop

    ; Bottom-right corner
    mov dh, 12
    mov dl, 45
    mov al, 217
    call put_border_char
    call border_step_delay

    ; Bottom edge: right to left
    mov cx, 39
    mov dl, 44
    mov dh, 12
    mov al, 196
solid_bottom_loop:
    call put_border_char
    call border_step_delay
    dec dl
    loop solid_bottom_loop

    ; Bottom-left corner
    mov dh, 12
    mov dl, 5
    mov al, 192
    call put_border_char
    call border_step_delay

    ; Left edge: bottom to top
    mov cx, 9
    mov dh, 11
    mov dl, 5
    mov al, 179
solid_left_loop:
    call put_border_char
    call border_step_delay
    dec dh
    loop solid_left_loop

    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_solid_border endp

; Short delay between characters during the initial border drawing.
; Kept separate from the slower delay used by the moving dashes.
border_step_delay proc
    push cx
    push dx

    mov cx, 1
bsd_outer:
    mov dx, 6000h
bsd_inner:
    dec dx
    jnz bsd_inner
    loop bsd_outer

    pop dx
    pop cx
    ret
border_step_delay endp

; ----------------------------------------------------------
; Write one character directly to video memory.
; Input: DH=row, DL=column, AL=character, BH=attribute.
; ----------------------------------------------------------
put_border_char proc
    push ax
    push bx
    push dx
    push di
    push es

    ; Keep the character in BL: loading B800h into AX would overwrite AL
    mov bl, al
    call calc_offset
    mov ax, 0b800h
    mov es, ax
    mov al, bl
    mov ah, bh
    mov es:[di], ax

    pop es
    pop di
    pop dx
    pop bx
    pop ax
    ret
put_border_char endp


; ----------------------------------------------------------
; Draw the purple rectangular border with a moving dash pattern.
; This runs only after draw_solid_border has completed.
; Pattern: two visible cells followed by two blank cells.
; dash_phase shifts the pattern by one cell on every animation frame.
; ----------------------------------------------------------
draw_dashed_border proc
    push ax
    push bx
    push cx
    push dx
    push si

    mov bh, 1dh                 ; Bright purple / magenta on blue background

    ; Animate only the top and bottom horizontal edges.
    ; Vertical edges and all four corners remain untouched.
    xor si, si
    mov cx, 39
dash_horizontal_loop:
    ; Two visible cells followed by two gaps.
    mov ax, si
    add al, dash_phase
    and al, 03h
    cmp al, 2
    jb dh_visible

    ; A space with black background creates a visible gap.
    mov bl, ' '
    jmp short dh_draw

dh_visible:
    mov bl, 196

dh_draw:
    mov ax, si
    add al, 6
    mov dl, al

    ; Top horizontal edge
    mov dh, 2
    mov al, bl
    call put_border_char

    ; Bottom horizontal edge
    mov dh, 12
    mov al, bl
    call put_border_char

    inc si
    loop dash_horizontal_loop

    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_dashed_border endp

; ----------------------------------------------------------
; Slow delay between dashed-border animation frames. Adjust the loop count to change speed.
; ----------------------------------------------------------
delay_tick proc
    push cx
    push dx

    mov cx, 0002h
outer_d:
    mov dx, 0ffffh
inner_d:
    dec dx
    jnz inner_d
    loop outer_d

    pop dx
    pop cx
    ret
delay_tick endp

; Print '$' terminated string at (DH = Row, DL = Col, DX = offset)
; ----------------------------------------------------------
print_at proc
    push ax
    push bx
    push dx
    push di
    push si
    push es

    call calc_offset        ; DI = (DH * 160) + (DL * 2)
    mov ax, 0b800h
    mov es, ax
    mov ah, 1fh             ; bright white on blue

p_loop:
    mov al, [si]            ; SI holds offset of string
    cmp al, '$'
    je p_done

    mov es:[di], ax
    inc si
    add di, 2
    jmp p_loop

p_done:
    pop es
    pop si
    pop di
    pop dx
    pop bx
    pop ax
    ret
print_at endp

print_static_ui proc
    push dx
    push si

    mov dh, 3
    mov dl, 8
    mov si, offset title_txt
    call print_at

    mov dh, 5
    mov dl, 8
    mov si, offset t1_lbl
    call print_at

    mov dh, 7
    mov dl, 8
    mov si, offset t2_lbl
    call print_at

    mov dh, 9
    mov dl, 8
    mov si, offset t3_lbl
    call print_at

    mov dh, 14
    mov dl, 5
    mov si, offset foot_txt
    call print_at

    pop si
    pop dx
    ret
    print_static_ui endp  
    

end main