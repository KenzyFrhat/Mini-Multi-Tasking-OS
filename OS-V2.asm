; ==========================================================
; MINI MULTI-TASKING OS (Intel 8086) - STAGE 5
; Task Control Blocks + task states + cooperative round-robin
; scheduler.
; Target : original 8086, TASM 5.1 / TLINK, DOSBox
; Status : NOT runtime-tested by the author of this file.
;
; Multitasking level of this stage:
;   LEVEL 1.5 - the scheduler chooses WHICH task procedure to
;   call next (round robin, only READY tasks), and keeps real
;   state in a TCB table. There is still NO context switch:
;   every task is a run-to-completion procedure that returns
;   by RET, on the one shared stack. Separate stacks and saved
;   CPU registers (real context switching) come in Stage 8.
;
; Also added (to make the states testable now):
;   P = pause (block COUNTER and SPINNER)
;   R = resume (BLOCKED -> READY)
;   T = TEST KEY: terminate the COUNTER task for good
; ==========================================================
.8086
.model small
.stack 200h

; ----------------------------------------------------------
; Colour attributes: (background << 4) OR foreground.
; ----------------------------------------------------------
ATTR_BG      equ 17h      ; light gray on blue (screen fill)
ATTR_BORDER  equ 1Bh      ; bright cyan on blue
ATTR_TITLE   equ 1Eh      ; yellow on blue
ATTR_NORMAL  equ 1Fh      ; bright white on blue
ATTR_LABEL   equ 17h      ; light gray on blue
ATTR_VALUE   equ 1Ah      ; bright green on blue
ATTR_SPIN    equ 1Eh      ; yellow on blue
ATTR_ERR     equ 1Ch      ; light red on blue
ATTR_HEADER  equ 70h      ; black on light gray (header/footer bars)
ATTR_HDR_OK  equ 72h      ; green on light gray
ATTR_HDR_ERR equ 74h      ; red on light gray

; ----------------------------------------------------------
; Outer frame coordinates (row/column, 0-based)
; ----------------------------------------------------------
FR_TOP       equ 1
FR_BOT       equ 23
FR_LEFT      equ 0
FR_RIGHT     equ 79

; ----------------------------------------------------------
; Temporary pacing (loop counts, so speed depends on DOSBox).
; Stage 7 replaces these with the BIOS timer. Masks = 2^n - 1.
; ----------------------------------------------------------
SPIN_MASK    equ 03FFh    ; spinner steps once per 1024 of ITS calls
DASH_MASK    equ 0FFFh    ; border dashes move once per 4096 ticks
UI_MASK      equ 03FFh    ; panels refresh once per 1024 ticks
BORDER_DELAY equ 3000h    ; per-character delay of initial border

; ----------------------------------------------------------
; Scheduler constants
; ----------------------------------------------------------
NUM_TASKS    equ 3
NO_TASK      equ 0FFh     ; "no task is running"

IDX_COUNTER equ 0        ; task indexes = positions in tcb_table
IDX_SPINNER equ 1
IDX_KEYBOARD equ 2

ST_READY      equ 0       ; can be chosen by the scheduler
ST_RUNNING    equ 1       ; owns the CPU right now
ST_BLOCKED    equ 2       ; waiting; scheduler skips it
ST_TERMINATED equ 3       ; finished for good; scheduler skips it

; ----------------------------------------------------------
; Task Control Block layout (offsets inside one 6-byte record):
;   TCB_ID    : task number shown to the user (1..3)
;   TCB_STATE : one of the ST_xxx values (EXECUTION STATE)
;   TCB_ENTRY : address of the task procedure (DESCRIPTION)
;   TCB_RUNS  : how many times the scheduler dispatched it
; There is no saved-register / stack field yet: with
; run-to-completion tasks there is no CPU context to save.
; Stage 8 adds SS and SP (the saved CONTEXT).
; ----------------------------------------------------------
TCB_ID       equ 0
TCB_STATE    equ 1
TCB_ENTRY    equ 2
TCB_RUNS     equ 4
TCB_SIZE     equ 6

.data
    ; ---- text ('$' terminated, printed by print_at) ----
    hdr_title db 'MINI MULTI-TASKING OPERATING SYSTEM$'
    hdr_cpu   db 'INTEL 8086$'
    hdr_stat  db 'SYSTEM STATUS:$'
    hdr_run   db 'RUNNING$'
    hdr_pause db 'PAUSED $'

    ttl_tm    db ' TASK MANAGER $'
    ttl_live  db ' LIVE TASK DISPLAY $'
    ttl_mon   db ' SYSTEM MONITOR $'
    ttl_ctl   db ' CONTROL PANEL $'

    tm_h_id   db 'ID$'
    tm_h_name db 'TASK NAME$'
    tm_h_st   db 'STATE$'
    tm_h_runs db 'RUNS (HEX)$'

    ; Names are padded to 10 characters so a shorter name fully
    ; overwrites a longer one on the screen.
    nm_cnt    db 'COUNTER   $'
    nm_spn    db 'SPINNER   $'
    nm_kbd    db 'KEYBOARD  $'
    nm_idle   db 'IDLE      $'
    name_str  dw offset nm_cnt, offset nm_spn, offset nm_kbd, offset nm_idle

    txt_ready  db 'READY     $'
    txt_run    db 'RUNNING   $'
    txt_block  db 'BLOCKED   $'
    txt_term   db 'TERMINATED$'
    state_str dw offset txt_ready, offset txt_run, offset txt_block, offset txt_term
    state_attr db ATTR_NORMAL, ATTR_VALUE, ATTR_TITLE, ATTR_ERR

    lv_cnt    db 'Counter  :$'
    lv_spn    db 'Spinner  :$'
    lv_key    db 'Last key :$'

    mn_cur    db 'Current task :$'
    mn_tot    db 'Total tasks  :$'
    mn_ctx    db 'Dispatches   :$'
    mn_sch    db 'Scheduler    :$'
    mn_sched  db 'COOPERATIVE RR$'

    ct_esc    db 'ESC : Exit$'
    ct_p      db 'P : Pause$'
    ct_r      db 'R : Resume$'
    ct_t      db 'T : Terminate Task 1 (test)$'
    note_txt  db 'Stage 5: TCBs + cooperative round robin. No context switch yet.$'
    foot_txt  db ' ESC = exit  |  Stage 5: TCB table + cooperative scheduler$'

    ; ---- Task Control Block table (NUM_TASKS records of TCB_SIZE) ----
    tcb_table db 1, ST_READY
              dw offset task_counter, 0
              db 2, ST_READY
              dw offset task_spinner, 0
              db 3, ST_READY
              dw offset task_keyboard, 0

    ; ---- scheduler data ----
    current_task  db NO_TASK      ; index of the RUNNING task, or NO_TASK
    rr_index      db NUM_TASKS-1  ; last task dispatched (so we start at 0)
    dispatch_count dw 0           ; total dispatches (NOT context switches)

    ; ---- task-private data (a task keeps its state in memory) ----
    spin_chars db '|', '/', '-', '\'
    counter_val dw 0
    spin_idx    dw 0              ; which spinner frame
    spin_div    dw 0              ; spinner's private call counter
    last_key    db 0

    ; ---- system data ----
    exit_flag   db 0
    sys_paused  db 0
    tick_count  dw 0              ; main-loop iterations
    dash_phase  db 0

    ; ---- parameters of draw_box ----
    box_row     db 0
    box_col     db 0
    box_h       db 0
    box_w       db 0

.code
; ==========================================================
; MODULE 1 - SYSTEM INITIALIZATION / MAIN LOOP / SHUTDOWN
; ==========================================================
main proc
    mov ax, @data
    mov ds, ax

    call init_video
    call clear_screen
    call draw_ui
    call draw_solid_border
    call refresh_panels     ; first picture of the real TCB state

main_loop:
    call scheduler_dispatch ; ONE scheduling decision per pass

    inc tick_count
    mov ax, tick_count
    and ax, UI_MASK
    jnz no_refresh
    call refresh_panels     ; throttled: a snapshot of the TCBs
no_refresh:

    cmp exit_flag, 0
    jne shutdown

    mov ax, tick_count
    and ax, DASH_MASK
    jnz main_loop
    inc dash_phase
    and dash_phase, 03h
    call draw_dashed_border
    jmp main_loop

shutdown:
    call restore_video
    mov ax, 4c00h
    int 21h
main endp

; ==========================================================
; MODULE 2 - VIDEO MODE / CURSOR (BIOS INT 10h)
; ==========================================================
init_video proc
    push ax
    push cx
    mov ax, 0003h           ; 80x25 colour text, also clears screen
    int 10h
    mov ah, 01h             ; set cursor shape
    mov cx, 2000h           ; bit 5 of CH = 1 -> cursor hidden
    int 10h
    pop cx
    pop ax
    ret
init_video endp

restore_video proc
    push ax
    mov ax, 0003h           ; clears screen, restores cursor for DOS
    int 10h
    pop ax
    ret
restore_video endp

; ==========================================================
; MODULE 3 - VIDEO MEMORY PRIMITIVES (segment 0B800h)
; ==========================================================
clear_screen proc
    push ax
    push cx
    push di
    push es
    mov ax, 0b800h
    mov es, ax
    xor di, di
    mov ax, 1720h           ; AH=ATTR_BG, AL=' '
    mov cx, 2000
    cld
    rep stosw
    pop es
    pop di
    pop cx
    pop ax
    ret
clear_screen endp

; DI = DH*160 + DL*2. Input: DH=row, DL=col. Output: DI.
calc_offset proc
    push ax
    push bx
    push cx
    push dx
    mov cl, dl              ; MUL destroys DX, keep the column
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

; Write one cell. DH=row, DL=col, AL=char, BH=attribute.
put_cell proc
    push ax
    push bx
    push dx
    push di
    push es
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
put_cell endp

; Fill one whole row. DH=row, BL=attribute.
fill_row proc
    push ax
    push cx
    push dx
    push di
    push es
    mov dl, 0
    call calc_offset
    mov ax, 0b800h
    mov es, ax
    mov ah, bl
    mov al, ' '
    mov cx, 80
    cld
    rep stosw
    pop es
    pop di
    pop dx
    pop cx
    pop ax
    ret
fill_row endp

; Print a '$'-terminated string.
; Input: DH=row, DL=col, SI=string offset, BL=attribute.
print_at proc
    push ax
    push bx
    push dx
    push si
    push di
    push es
    call calc_offset
    mov ax, 0b800h
    mov es, ax
    mov ah, bl
p_loop:
    mov al, [si]
    cmp al, '$'
    je p_done
    mov es:[di], ax
    inc si
    add di, 2
    jmp p_loop
p_done:
    pop es
    pop di
    pop si
    pop dx
    pop bx
    pop ax
    ret
print_at endp

; ==========================================================
; MODULE 4 - HEXADECIMAL CONVERSION
; Input: AX=value, DH=row, DL=col, BL=attribute. 4 hex digits.
; Preserves all registers.
; ==========================================================
print_hex_at proc
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push es

    mov si, ax
    mov ch, bl              ; CH = attribute, CL = digit counter
    call calc_offset
    mov ax, 0b800h
    mov es, ax
    mov cl, 4
hex_nibble:
    rol si, 1               ; 8086: shift/rotate immediate is only 1
    rol si, 1
    rol si, 1
    rol si, 1
    mov ax, si
    and al, 0fh
    cmp al, 9
    jbe hex_digit
    add al, 7               ; skip the gap between '9' and 'A'
hex_digit:
    add al, '0'
    mov ah, ch
    mov es:[di], ax
    add di, 2
    dec cl
    jnz hex_nibble

    pop es
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
print_hex_at endp

; ==========================================================
; MODULE 5 - TASK CONTROL BLOCKS AND SCHEDULER
; ==========================================================

; AL = task index (0..NUM_TASKS-1)  ->  BX = address of its TCB.
; Preserves AL (and everything except BX).
tcb_address proc
    push ax
    xor ah, ah
    mov bl, TCB_SIZE
    mul bl                  ; AX = index * 6 (8-bit multiply)
    add ax, offset tcb_table
    mov bx, ax
    pop ax
    ret
tcb_address endp

; Change a task's state. AL = task index, AH = new state.
; TERMINATED is final: once there, the state never changes.
set_task_state proc
    push bx
    call tcb_address
    cmp byte ptr [bx+TCB_STATE], ST_TERMINATED
    je sts_done
    mov [bx+TCB_STATE], ah
sts_done:
    pop bx
    ret
set_task_state endp

; One scheduling decision + dispatch (cooperative round robin).
;   1. the task that just returned (still RUNNING) becomes READY
;   2. starting AFTER the last dispatched task, find a READY one
;   3. mark it RUNNING, count it, and CALL its procedure
; The task gets the CPU until it RETs: it is never interrupted.
scheduler_dispatch proc
    push ax
    push bx
    push cx

    ; --- 1. the previous task yielded by returning ---
    cmp current_task, NO_TASK
    je sd_no_prev
    mov al, current_task
    call tcb_address
    cmp byte ptr [bx+TCB_STATE], ST_RUNNING
    jne sd_no_prev          ; it changed its own state: keep that
    mov byte ptr [bx+TCB_STATE], ST_READY
sd_no_prev:
    mov current_task, NO_TASK

    ; --- 2. search for the next READY task, wrapping around ---
    mov cx, NUM_TASKS       ; look at each task at most once
    mov al, rr_index
sd_search:
    inc al
    cmp al, NUM_TASKS
    jb sd_idx_ok
    xor al, al              ; wrap to task 0
sd_idx_ok:
    call tcb_address
    cmp byte ptr [bx+TCB_STATE], ST_READY
    je sd_found
    loop sd_search
    jmp short sd_done       ; nobody is READY: idle this pass

    ; --- 3. dispatch ---
sd_found:
    mov rr_index, al
    mov current_task, al
    mov byte ptr [bx+TCB_STATE], ST_RUNNING
    inc word ptr [bx+TCB_RUNS]
    inc dispatch_count
    call word ptr [bx+TCB_ENTRY]    ; indirect near call into the task
sd_done:
    pop cx
    pop bx
    pop ax
    ret
scheduler_dispatch endp

; ==========================================================
; MODULE 6 - USER INTERFACE DRAWING
; ==========================================================

; Draw a single-line box in ATTR_BORDER.
; Input: DH=top row, DL=left col, CH=height, CL=width (both >= 3).
draw_box proc
    push ax
    push bx
    push cx
    push dx

    mov box_row, dh
    mov box_col, dl
    mov box_h, ch
    mov box_w, cl
    mov bh, ATTR_BORDER

    mov dh, box_row         ; top-left corner
    mov dl, box_col
    mov al, 218
    call put_cell

    mov cl, box_w           ; top edge
    sub cl, 2
    xor ch, ch
box_top:
    inc dl
    mov al, 196
    call put_cell
    loop box_top

    inc dl                  ; top-right corner
    mov al, 191
    call put_cell

    mov cl, box_h           ; left and right edges
    sub cl, 2
    xor ch, ch
box_sides:
    inc dh
    mov dl, box_col
    mov al, 179
    call put_cell
    mov dl, box_col
    add dl, box_w
    dec dl
    mov al, 179
    call put_cell
    loop box_sides

    inc dh                  ; bottom-left corner
    mov dl, box_col
    mov al, 192
    call put_cell

    mov cl, box_w           ; bottom edge
    sub cl, 2
    xor ch, ch
box_bottom:
    inc dl
    mov al, 196
    call put_cell
    loop box_bottom

    inc dl                  ; bottom-right corner
    mov al, 217
    call put_cell

    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_box endp

; Header status text follows the real sys_paused flag.
draw_system_status proc
    push bx
    push dx
    push si
    mov dh, 0
    mov dl, 71
    cmp sys_paused, 0
    jne dss_paused
    mov si, offset hdr_run
    mov bl, ATTR_HDR_OK
    jmp short dss_draw
dss_paused:
    mov si, offset hdr_pause
    mov bl, ATTR_HDR_ERR
dss_draw:
    call print_at
    pop si
    pop dx
    pop bx
    ret
draw_system_status endp

; Draw every static part of the screen once.
draw_ui proc
    push ax
    push bx
    push cx
    push dx
    push si

    ; ---- header bar, row 0 ----
    mov bl, ATTR_HEADER
    mov dh, 0
    call fill_row
    mov dl, 2
    mov si, offset hdr_title
    call print_at
    mov dl, 41
    mov si, offset hdr_cpu
    call print_at
    mov dl, 56
    mov si, offset hdr_stat
    call print_at
    call draw_system_status

    ; ---- footer bar, row 24 ----
    mov bl, ATTR_HEADER
    mov dh, 24
    call fill_row
    mov dl, 1
    mov si, offset foot_txt
    call print_at

    ; ---- TASK MANAGER box: rows 3..8, cols 2..77 ----
    mov dh, 3
    mov dl, 2
    mov ch, 6
    mov cl, 76
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 3
    mov dl, 4
    mov si, offset ttl_tm
    call print_at
    mov dh, 4
    mov dl, 4
    mov si, offset tm_h_id
    call print_at
    mov dl, 9
    mov si, offset tm_h_name
    call print_at
    mov dl, 30
    mov si, offset tm_h_st
    call print_at
    mov dl, 44
    mov si, offset tm_h_runs
    call print_at
    mov bl, ATTR_NORMAL     ; task names (IDs/states/runs: refresh_panels)
    mov dl, 9
    mov dh, 5
    mov si, offset nm_cnt
    call print_at
    mov dh, 6
    mov si, offset nm_spn
    call print_at
    mov dh, 7
    mov si, offset nm_kbd
    call print_at

    ; ---- LIVE TASK DISPLAY box: rows 10..15, cols 2..38 ----
    mov dh, 10
    mov dl, 2
    mov ch, 6
    mov cl, 37
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 10
    mov dl, 4
    mov si, offset ttl_live
    call print_at
    mov bl, ATTR_LABEL
    mov dl, 4
    mov dh, 11
    mov si, offset lv_cnt
    call print_at
    mov dh, 12
    mov si, offset lv_spn
    call print_at
    mov dh, 13
    mov si, offset lv_key
    call print_at

    ; ---- SYSTEM MONITOR box: rows 10..15, cols 41..77 ----
    mov dh, 10
    mov dl, 41
    mov ch, 6
    mov cl, 37
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 10
    mov dl, 43
    mov si, offset ttl_mon
    call print_at
    mov bl, ATTR_LABEL
    mov dl, 43
    mov dh, 11
    mov si, offset mn_cur
    call print_at
    mov dh, 12
    mov si, offset mn_tot
    call print_at
    mov dh, 13
    mov si, offset mn_ctx
    call print_at
    mov dh, 14
    mov si, offset mn_sch
    call print_at
    mov bh, ATTR_VALUE      ; total tasks comes from the constant
    mov al, NUM_TASKS+'0'
    mov dh, 12
    mov dl, 58
    call put_cell
    mov bl, ATTR_VALUE
    mov dh, 14
    mov si, offset mn_sched
    call print_at

    ; ---- CONTROL PANEL box: rows 17..19, cols 2..77 ----
    mov dh, 17
    mov dl, 2
    mov ch, 3
    mov cl, 76
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 17
    mov dl, 4
    mov si, offset ttl_ctl
    call print_at
    mov bl, ATTR_NORMAL
    mov dh, 18
    mov dl, 4
    mov si, offset ct_esc
    call print_at
    mov dl, 20
    mov si, offset ct_p
    call print_at
    mov dl, 34
    mov si, offset ct_r
    call print_at
    mov dl, 49
    mov si, offset ct_t
    call print_at

    ; ---- note, row 21 ----
    mov bl, ATTR_LABEL
    mov dh, 21
    mov dl, 4
    mov si, offset note_txt
    call print_at

    call show_key_status

    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_ui endp

; Redraw Task Manager rows and System Monitor values FROM THE TCBs.
; What is shown is read from the real scheduler data, never from
; "which procedure was called".
refresh_panels proc
    push ax
    push bx
    push cx
    push dx
    push si
    push di

    mov di, offset tcb_table
    mov dh, 5               ; first task row
    mov cx, NUM_TASKS
rp_row:
    mov al, [di+TCB_ID]     ; ID digit
    add al, '0'
    mov bh, ATTR_NORMAL
    mov dl, 4
    call put_cell

    mov al, [di+TCB_STATE]  ; state text, coloured by state
    xor ah, ah
    mov si, ax
    mov bl, state_attr[si]  ; byte table: index = state
    shl si, 1
    mov si, state_str[si]   ; word table: index = state * 2
    mov dl, 30
    call print_at

    mov ax, [di+TCB_RUNS]   ; execution counter
    mov dl, 44
    mov bl, ATTR_VALUE
    call print_hex_at

    add di, TCB_SIZE
    inc dh
    loop rp_row

    ; --- monitor: current task name ---
    mov al, current_task
    cmp al, NO_TASK
    jne rp_have_task
    mov al, NUM_TASKS       ; index NUM_TASKS = "IDLE" string
rp_have_task:
    xor ah, ah
    shl ax, 1
    mov si, ax
    mov si, name_str[si]
    mov bl, ATTR_VALUE
    mov dh, 11
    mov dl, 58
    call print_at

    ; --- monitor: dispatch counter ---
    mov ax, dispatch_count
    mov dh, 13
    mov dl, 58
    call print_hex_at

    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
refresh_panels endp

; ==========================================================
; MODULE 7 - TASKS (run-to-completion procedures)
; ==========================================================
task_counter proc
    push ax
    push bx
    push dx
    inc counter_val
    mov ax, counter_val
    mov dh, 11
    mov dl, 15
    mov bl, ATTR_VALUE
    call print_hex_at
    pop dx
    pop bx
    pop ax
    ret
task_counter endp

task_spinner proc
    push ax
    push bx
    push dx
    mov ax, spin_div        ; the spinner counts ITS OWN calls
    inc spin_div
    and ax, SPIN_MASK
    jnz spin_done           ; not time to step: return at once
    mov bx, spin_idx
    and bx, 0003h
    mov al, spin_chars[bx]
    inc spin_idx
    mov bh, ATTR_SPIN
    mov dh, 12
    mov dl, 15
    call put_cell
spin_done:
    pop dx
    pop bx
    pop ax
    ret
task_spinner endp

task_keyboard proc
    push ax
    push bx
    mov ah, 01h             ; peek: ZF=1 -> no key waiting
    int 16h
    jz kb_done
    mov ah, 00h             ; consume it (returns at once)
    int 16h                 ; AL = ASCII
    mov last_key, al
    cmp al, 1bh
    jne kb_not_esc
    mov exit_flag, 1
    jmp short kb_show
kb_not_esc:
    mov bl, al
    or bl, 20h              ; fold upper case to lower case
    cmp bl, 'p'
    jne kb_not_p
    call pause_tasks
    jmp short kb_show
kb_not_p:
    cmp bl, 'r'
    jne kb_not_r
    call resume_tasks
    jmp short kb_show
kb_not_r:
    cmp bl, 't'
    jne kb_show
    call terminate_counter
kb_show:
    call show_key_status
kb_done:
    pop bx
    pop ax
    ret
task_keyboard endp

; Draw last_key as hex plus a printable character.
show_key_status proc
    push ax
    push bx
    push dx
    mov al, last_key
    xor ah, ah
    mov dh, 13
    mov dl, 15
    mov bl, ATTR_VALUE
    call print_hex_at
    mov al, last_key
    cmp al, 20h
    jb ks_dot
    cmp al, 7eh
    jbe ks_char
ks_dot:
    mov al, '.'
ks_char:
    mov bh, ATTR_VALUE
    mov dh, 13
    mov dl, 21
    call put_cell
    pop dx
    pop bx
    pop ax
    ret
show_key_status endp

; ----------------------------------------------------------
; State-changing commands used by the keyboard task.
; ----------------------------------------------------------
pause_tasks proc
    push ax
    mov ah, ST_BLOCKED
    mov al, IDX_COUNTER
    call set_task_state
    mov al, IDX_SPINNER
    call set_task_state
    mov sys_paused, 1
    call draw_system_status
    call refresh_panels
    pop ax
    ret
pause_tasks endp

resume_tasks proc
    push ax
    mov al, IDX_COUNTER
    call resume_one
    mov al, IDX_SPINNER
    call resume_one
    mov sys_paused, 0
    call draw_system_status
    call refresh_panels
    pop ax
    ret
resume_tasks endp

; AL = task index. Only a BLOCKED task becomes READY.
resume_one proc
    push ax
    push bx
    call tcb_address
    cmp byte ptr [bx+TCB_STATE], ST_BLOCKED
    jne ro_done
    mov byte ptr [bx+TCB_STATE], ST_READY
ro_done:
    pop bx
    pop ax
    ret
resume_one endp

; TEST KEY: finish the COUNTER task forever (to prove that the
; scheduler skips TERMINATED tasks).
terminate_counter proc
    push ax
    mov ah, ST_TERMINATED
    mov al, IDX_COUNTER
    call set_task_state
    call refresh_panels
    pop ax
    ret
terminate_counter endp

; ==========================================================
; MODULE 8 - ANIMATED OUTER BORDER
; ==========================================================
border_step_delay proc
    push cx
    push dx
    mov cx, 1
bsd_outer:
    mov dx, BORDER_DELAY
bsd_inner:
    dec dx
    jnz bsd_inner
    loop bsd_outer
    pop dx
    pop cx
    ret
border_step_delay endp

draw_solid_border proc
    push ax
    push bx
    push cx
    push dx

    mov bh, ATTR_BORDER

    mov dh, FR_TOP          ; top-left corner
    mov dl, FR_LEFT
    mov al, 218
    call put_cell
    call border_step_delay

    mov cx, FR_RIGHT-FR_LEFT-1      ; top edge
    mov dl, FR_LEFT+1
dsb_top:
    mov al, 196
    call put_cell
    call border_step_delay
    inc dl
    loop dsb_top

    mov dl, FR_RIGHT        ; top-right corner
    mov al, 191
    call put_cell
    call border_step_delay

    mov cx, FR_BOT-FR_TOP-1         ; right edge
    mov dh, FR_TOP+1
dsb_right:
    mov al, 179
    call put_cell
    call border_step_delay
    inc dh
    loop dsb_right

    mov dh, FR_BOT          ; bottom-right corner
    mov al, 217
    call put_cell
    call border_step_delay

    mov cx, FR_RIGHT-FR_LEFT-1      ; bottom edge
    mov dl, FR_RIGHT-1
dsb_bottom:
    mov al, 196
    call put_cell
    call border_step_delay
    dec dl
    loop dsb_bottom

    mov dl, FR_LEFT         ; bottom-left corner
    mov al, 192
    call put_cell
    call border_step_delay

    mov cx, FR_BOT-FR_TOP-1         ; left edge
    mov dh, FR_BOT-1
dsb_left:
    mov al, 179
    call put_cell
    call border_step_delay
    dec dh
    loop dsb_left

    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_solid_border endp

draw_dashed_border proc
    push ax
    push bx
    push cx
    push dx
    push si

    mov bh, ATTR_BORDER
    xor si, si
    mov cx, FR_RIGHT-FR_LEFT-1
dash_loop:
    mov ax, si
    add al, dash_phase
    and al, 03h
    cmp al, 2
    jb dash_visible
    mov bl, ' '
    jmp short dash_draw
dash_visible:
    mov bl, 196
dash_draw:
    mov ax, si
    add al, FR_LEFT+1
    mov dl, al
    mov dh, FR_TOP
    mov al, bl
    call put_cell
    mov dh, FR_BOT
    mov al, bl
    call put_cell
    inc si
    loop dash_loop

    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_dashed_border endp

end main