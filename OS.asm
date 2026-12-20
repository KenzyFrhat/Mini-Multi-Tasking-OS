; ==========================================================
; MINI MULTI-TASKING OS (Intel 8086) - STAGE 9
; INTERACTIVE COMMAND SHELL on top of the Stage 8 kernel.
; Target : original 8086, TASM 5.1 / TLINK, DOSBox
; Status : NOT runtime-tested on real TASM/DOSBox by the author
;          (the logic was run in an emulator, see the report).
;
; What is new compared with Stage 8:
;   - a COMMAND CONSOLE panel with an "OS>" prompt;
;   - the KEYBOARD task is now the SHELL: it polls the keyboard
;     (never blocks), edits a command line (Enter, Backspace,
;     upper/lower case), then parses and executes it;
;   - commands: HELP TASKS STATUS INFO <id> PAUSE <id>
;     RESUME <id> KILL <id> CLEAR EXIT   (ESC still exits);
;   - the old hot keys P / R / T were removed: letters now belong
;     to the command line (PAUSE / RESUME / KILL replace them);
;   - task ids shown to the user are 0..3 (COUNTER = 0).
; The scheduler, TCBs, init_tasks, switch_to_task, yield and
; scheduler_dispatch are UNCHANGED: the shell is just one more
; piece of code running inside a normal cooperative task, so the
; other tasks keep running while the user types (the shell polls
; one key per turn and then calls yield).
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
; Timing, in BIOS ticks (1 tick = 1/18.2065 s = about 55 ms).
; ----------------------------------------------------------
COUNTER_TICKS equ 1       ; Task 1 increments once per tick (~18 / s)
SPIN_TICKS    equ 2       ; Task 2 changes symbol every 2 ticks (~9 / s)
UI_TICKS      equ 1       ; panels refresh every tick
DASH_TICKS    equ 3       ; border dashes move every 3 ticks
BORDER_CELLS_PER_TICK equ 4   ; initial border: 4 cells per tick

; ----------------------------------------------------------
; Scheduler constants
; ----------------------------------------------------------
NUM_TASKS    equ 4
NO_TASK      equ 0FFh     ; "no task is running" (the kernel runs)

IDX_COUNTER  equ 0        ; task indexes = positions in tcb_table
IDX_SPINNER  equ 1
IDX_KEYBOARD equ 2
IDX_MONITOR  equ 3

ST_READY      equ 0       ; can be chosen by the scheduler
ST_RUNNING    equ 1       ; owns the CPU right now
ST_BLOCKED    equ 2       ; waiting; scheduler skips it
ST_TERMINATED equ 3       ; finished for good; scheduler skips it

; ----------------------------------------------------------
; Task Control Block layout (offsets inside one 10-byte record):
;   TCB_ID    : task number shown to the user (0..3)
;   TCB_STATE : one of the ST_xxx values        (EXECUTION STATE)
;   TCB_ENTRY : address of the task procedure   (DESCRIPTION)
;   TCB_RUNS  : how many times it was dispatched (STATISTICS)
;   TCB_SS    : saved stack segment             (SAVED CONTEXT)
;   TCB_SP    : saved stack pointer             (SAVED CONTEXT)
; The registers themselves are NOT in the TCB: they are pushed
; on the task's own stack, and TCB_SS:TCB_SP points at them.
; ----------------------------------------------------------
TCB_ID       equ 0
TCB_STATE    equ 1
TCB_ENTRY    equ 2
TCB_RUNS     equ 4
TCB_SS       equ 6
TCB_SP       equ 8
TCB_SIZE     equ 10

STACK_SIZE   equ 512      ; bytes of private stack per task
STACKS_TOTAL equ NUM_TASKS*STACK_SIZE

; ----------------------------------------------------------
; Command shell constants (screen rows/columns are 0-based)
; ----------------------------------------------------------
CMD_MAX      equ 40       ; longest command line (characters)
CMD_BUF_SIZE equ CMD_MAX+1; +1 for the 0 terminator
NUM_CMDS     equ 9        ; entries in cmd_table
OUT_TOP      equ 16       ; first row of the console output area
OUT_BOT      equ 20       ; last row of the console output area
PROMPT_ROW   equ 21       ; row of the "OS> " prompt
OUT_COL      equ 4        ; first column of console text
OUT_MAXCOL   equ 75       ; last usable column (box border is col 77)

.data
    ; ---- text ('$' terminated, printed by print_at) ----
    hdr_title db 'MINI MULTI-TASKING OPERATING SYSTEM$'
    hdr_cpu   db 'INTEL 8086$'
    hdr_stat  db 'SYSTEM STATUS:$'
    hdr_run   db 'RUNNING$'

    ttl_tm    db ' TASK MANAGER $'
    ttl_live  db ' LIVE TASK DISPLAY $'
    ttl_mon   db ' SYSTEM MONITOR $'
    ttl_con   db ' COMMAND CONSOLE $'

    tm_h_id   db 'ID$'
    tm_h_name db 'TASK NAME$'
    tm_h_st   db 'STATE$'
    tm_h_runs db 'RUNS (HEX)$'
    tm_h_sp   db 'SAVED SP$'

    ; Names are padded to 10 characters so a shorter name fully
    ; overwrites a longer one on the screen.
    nm_cnt    db 'COUNTER   $'
    nm_spn    db 'SPINNER   $'
    nm_kbd    db 'KEYBOARD  $'
    nm_mon    db 'MONITOR   $'

    txt_ready  db 'READY     $'
    txt_run    db 'RUNNING   $'
    txt_block  db 'BLOCKED   $'
    txt_term   db 'TERMINATED$'
    state_str dw offset txt_ready, offset txt_run, offset txt_block, offset txt_term
    state_attr db ATTR_NORMAL, ATTR_VALUE, ATTR_TITLE, ATTR_ERR

    lv_cnt    db 'Counter  :$'
    lv_spn    db 'Spinner  :$'
    lv_key    db 'Last key :$'

    mn_sch    db 'Scheduler    :$'
    mn_dsp    db 'Dispatches   :$'
    mn_ctx    db 'Ctx switches :$'
    mn_tick   db 'Timer ticks  :$'
    mn_sched  db 'COOPERATIVE RR$'

    foot_txt  db ' ESC = exit  |  Stage 9: command shell (type HELP)$'

    ; ---- Task Control Block table (NUM_TASKS records of TCB_SIZE) ----
    ; per record: ID, STATE | ENTRY, RUNS, SS, SP (SS and SP are filled by init_tasks)
    tcb_table db 0, ST_READY
              dw offset task_counter, 0, 0, 0
              db 1, ST_READY
              dw offset task_spinner, 0, 0, 0
              db 2, ST_READY
              dw offset task_keyboard, 0, 0, 0
              db 3, ST_READY
              dw offset task_monitor, 0, 0, 0

    ; ---- scheduler data ----
    current_task   db NO_TASK     ; index of the task that owns the CPU, or NO_TASK
    rr_index       db NUM_TASKS-1 ; last task dispatched (so the search starts at 0)
    dispatch_count dw 0           ; times the scheduler handed the CPU to a task
    ctx_switches   dw 0           ; stack switches (2 per dispatch: in and out)
    kernel_ss      dw 0           ; the scheduler's own SS:SP while a task runs
    kernel_sp      dw 0

    ; ---- one private stack per task (grows DOWNWARD from its end) ----
    task_stacks db STACKS_TOTAL dup(?)

    ; ---- task-private data (kept in memory, not in registers) ----
    spin_chars db '|', '/', '-', '\'
    counter_val dw 0
    spin_idx    dw 0
    last_key    db 0

    ; ---- system data ----
    exit_flag   db 0
    dash_phase  db 0

    ; ---- timer data (BIOS tick counts, 16 bit) ----
    now_tick      dw 0
    last_counter  dw 0
    last_spin     dw 0
    last_ui       dw 0
    last_dash     dw 0
    bsd_count     db 0

    ; ---- parameters of draw_box ----
    box_row     db 0
    box_col     db 0
    box_h       db 0
    box_w       db 0

    ; ---- COMMAND SHELL data ----
    name_tbl    dw offset nm_cnt, offset nm_spn, offset nm_kbd, offset nm_mon

    cmd_buf     db CMD_BUF_SIZE dup(0)  ; the command line being typed (0-terminated)
    cmd_len     db 0                    ; characters typed so far
    cmd_ptr     dw 0                    ; parser result: start of the command word
    arg_ptr     dw 0                    ; parser result: start of the argument (0 = none)
    con_row     db OUT_TOP              ; console output cursor
    con_col     db OUT_COL
    con_nlp     db 0                    ; 1 = a new line is pending (see con_sync)

    ; command names (0-terminated, UPPER case) and the dispatch table
    cn_help     db 'HELP',0
    cn_tasks    db 'TASKS',0
    cn_status   db 'STATUS',0
    cn_info     db 'INFO',0
    cn_pause    db 'PAUSE',0
    cn_resume   db 'RESUME',0
    cn_kill     db 'KILL',0
    cn_clear    db 'CLEAR',0
    cn_exit     db 'EXIT',0
    cmd_table   dw offset cn_help,   offset cmd_help
                dw offset cn_tasks,  offset cmd_tasks
                dw offset cn_status, offset cmd_status
                dw offset cn_info,   offset cmd_info
                dw offset cn_pause,  offset cmd_pause
                dw offset cn_resume, offset cmd_resume
                dw offset cn_kill,   offset cmd_kill
                dw offset cn_clear,  offset cmd_clear
                dw offset cn_exit,   offset cmd_exit

    ; ---- shell texts ('$' terminated) ----
    s_prompt    db 'OS> $'
    s_welcome   db 'Type HELP to see available commands.$'
    s_hp0       db 'AVAILABLE COMMANDS$'
    s_hp1       db 'HELP   TASKS   STATUS   CLEAR   EXIT$'
    s_hp2       db 'INFO <ID>   PAUSE <ID>   RESUME <ID>   KILL <ID>$'
    s_hp3       db 'ID = task number 0..3      (ESC also exits)$'
    s_thdr      db 'ID   NAME       STATE$'
    s_sys       db 'SYSTEM STATUS: $'
    s_tot       db 'TOTAL TASKS: $'
    s_dsp       db 'DISPATCH COUNT: $'
    s_ctx       db 'CONTEXT SWITCHES: $'
    s_cur       db 'CURRENT TASK: $'
    s_tick      db 'SYSTEM TICK: $'
    s_iid       db 'TASK ID: $'
    s_iname     db 'NAME: $'
    s_istate    db 'STATE: $'
    s_iruns     db 'TOTAL RUNS: $'
    s_iss       db 'SAVED SS: $'
    s_isp       db 'SAVED SP: $'
    s_inote     db 'NOTE: THIS TASK IS RUNNING - SS:SP IS FROM ITS LAST YIELD$'
    s_ok        db '[OK] $'
    s_paused    db ' PAUSED.$'
    s_resumed   db ' RESUMED.$'
    s_killed    db ' TERMINATED.$'
    e_unknown   db '[ERROR] UNKNOWN COMMAND.$'
    e_noid      db '[ERROR] MISSING TASK ID.$'
    e_badid     db '[ERROR] INVALID TASK ID.$'
    e_already   db '[ERROR] TASK IS ALREADY BLOCKED.$'
    e_term      db '[ERROR] TASK IS TERMINATED.$'
    e_trans     db '[ERROR] INVALID STATE TRANSITION.$'
    e_prot      db '[ERROR] SHELL TASK IS PROTECTED.$'

.code
; ==========================================================
; MODULE 1 - SYSTEM INITIALIZATION / KERNEL LOOP / SHUTDOWN
; The main loop is the KERNEL: it runs on the original program
; stack and only decides who gets the CPU next.
; ==========================================================
main proc
    mov ax, @data
    mov ds, ax

    call init_video
    call clear_screen
    call init_tasks         ; private stack + first context for every task
    call draw_ui
    call draw_solid_border

main_loop:
    call update_time        ; read the BIOS tick counter once per pass
    call scheduler_dispatch ; run ONE task until it yields

    cmp exit_flag, 0
    jne shutdown

    mov si, offset last_dash        ; move the dashes once per DASH_TICKS
    mov cx, DASH_TICKS
    call timer_due
    jnc main_loop
    inc dash_phase
    and dash_phase, 03h
    call draw_dashed_border
    jmp main_loop

shutdown:
    call restore_video      ; we are on the original stack here
    mov ax, 4c00h
    int 21h
main endp

; ==========================================================
; MODULE 1B - TIMER MANAGEMENT (BIOS tick counter, INT 1Ah)
; ==========================================================

; Output: AX = low 16 bits of the BIOS tick count. Others preserved.
; INT 1Ah / AH=00h returns the count in CX:DX (ticks since midnight).
; Only the low word is used: it wraps after about 1 hour, but
; every comparison below is a MODULAR subtraction, so a wrap
; does not matter (only the elapsed difference is used).
get_ticks proc
    push cx
    push dx
    mov ah, 00h
    int 1Ah
    mov ax, dx
    pop dx
    pop cx
    ret
get_ticks endp

; Store the current tick in now_tick (called once per main loop pass).
update_time proc
    push ax
    call get_ticks
    mov now_tick, ax
    pop ax
    ret
update_time endp

; "Has the period elapsed?"  Input: SI = offset of a "last time" word,
; CX = period in ticks.  Output: CF=1 and the word updated when the
; period elapsed; CF=0 when it did not.  Other registers preserved.
; elapsed = now - last (unsigned, modular), due when elapsed >= period.
timer_due proc
    push ax
    mov ax, now_tick
    sub ax, [si]
    cmp ax, cx              ; CF=1 if elapsed < period
    jb td_not_due
    mov ax, now_tick
    mov [si], ax
    pop ax
    stc                     ; due
    ret
td_not_due:
    pop ax
    clc                     ; not due
    ret
timer_due endp

; Wait until the BIOS tick count changes (about 55 ms at most).
wait_next_tick proc
    push ax
    push cx
    call get_ticks
    mov cx, ax
wnt_loop:
    call get_ticks
    cmp ax, cx
    je wnt_loop
    pop cx
    pop ax
    ret
wait_next_tick endp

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
; MODULE 5 - TASK CONTROL BLOCKS, SCHEDULER, CONTEXT SWITCH
; ==========================================================

; AL = task index (0..NUM_TASKS-1)  ->  BX = address of its TCB.
; Preserves AL (and everything except BX).
tcb_address proc
    push ax
    xor ah, ah
    mov bl, TCB_SIZE
    mul bl                  ; AX = index * TCB_SIZE (8-bit multiply)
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


; Prepare every task BEFORE it ever runs. A task that has never run
; has no saved context, so we fabricate one: a stack that looks as if
; the task had just called yield. The first switch into it then
; "returns" into its entry point. Layout, lowest address first
; (= the order switch_to_task pops it):
;     ES DS BP DI SI DX CX BX AX FLAGS RETURN-ADDRESS
init_tasks proc
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    mov di, offset task_stacks      ; DI = start of this task's stack area
    xor al, al                      ; AL = task index
it_next:
    call tcb_address                ; BX = TCB of task AL
    mov si, di
    add si, STACK_SIZE              ; SI = just past the END (stack grows down)
    mov dx, [bx+TCB_ENTRY]
    sub si, 2
    mov [si], dx                    ; RET target = task entry point
    sub si, 2
    mov word ptr [si], 0202h        ; FLAGS image: IF=1 (interrupts on)
    mov cx, 7
it_regs:
    sub si, 2
    mov word ptr [si], 0            ; AX BX CX DX SI DI BP start as 0
    loop it_regs
    sub si, 2
    mov [si], ds                    ; DS
    sub si, 2
    mov [si], ds                    ; ES
    mov [bx+TCB_SP], si             ; saved SP = lowest word of the frame
    mov [bx+TCB_SS], ds             ; the stacks live in the data segment
    add di, STACK_SIZE              ; next task's stack area
    inc al
    cmp al, NUM_TASKS
    jb it_next
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
init_tasks endp

; ----------------------------------------------------------
; KERNEL -> TASK.   Input: BX = TCB of the task to run.
; Saves the kernel's context on the kernel stack, switches to the
; task's stack, restores the task's registers and RETurns into the
; task. It "comes back" (returns to its caller) only when the task
; calls yield, because yield restores the kernel stack and RETs.
; ----------------------------------------------------------
switch_to_task proc
    pushf
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    push ds
    push es
    mov kernel_ss, ss               ; remember where the kernel's stack is
    mov kernel_sp, sp
    cli                             ; SS and SP must change as ONE step
    mov ss, [bx+TCB_SS]
    mov sp, [bx+TCB_SP]
    inc ctx_switches
    pop es                          ; now on the TASK's stack
    pop ds
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    popf                            ; also restores IF (interrupts back on)
    ret                             ; into the task
switch_to_task endp

; ----------------------------------------------------------
; TASK -> KERNEL.   Called by a task with "call yield".
; The mirror image of switch_to_task.
; ----------------------------------------------------------
yield proc
    pushf
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    push ds
    push es
    mov al, current_task            ; which TCB is mine?
    call tcb_address                ; BX = my TCB
    cli
    mov [bx+TCB_SS], ss             ; save MY stack pointer in my TCB
    mov [bx+TCB_SP], sp
    inc ctx_switches
    mov ss, kernel_ss               ; back to the kernel's stack
    mov sp, kernel_sp
    pop es                          ; now on the KERNEL's stack
    pop ds
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    popf
    ret                             ; returns from switch_to_task
yield endp

; One scheduling decision + dispatch (cooperative round robin).
;   1. starting AFTER the last dispatched task, find a READY one
;   2. mark it RUNNING and count it
;   3. switch_to_task: the task runs until it calls yield
;   4. back in the kernel: a task that is still RUNNING becomes READY
scheduler_dispatch proc
    push ax
    push bx
    push cx

    mov cx, NUM_TASKS               ; look at each task at most once
    mov al, rr_index
sd_search:
    inc al
    cmp al, NUM_TASKS
    jb sd_idx_ok
    xor al, al                      ; wrap to task 0
sd_idx_ok:
    call tcb_address
    cmp byte ptr [bx+TCB_STATE], ST_READY
    je sd_found
    loop sd_search
    jmp short sd_done               ; nobody is READY: idle this pass

sd_found:
    mov rr_index, al
    mov current_task, al
    mov byte ptr [bx+TCB_STATE], ST_RUNNING
    inc word ptr [bx+TCB_RUNS]
    inc dispatch_count
    call switch_to_task             ; <-- the task runs here; BX = its TCB

    ; the task yielded and we are the kernel again
    mov al, current_task
    call tcb_address
    cmp byte ptr [bx+TCB_STATE], ST_RUNNING
    jne sd_after                    ; it blocked/terminated itself: keep that
    mov byte ptr [bx+TCB_STATE], ST_READY
sd_after:
    mov current_task, NO_TASK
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

; Draw every static part of the screen once.
; Layout (rows): 0 header | 1 frame | 2..8 TASK MANAGER |
; 9..14 LIVE + MONITOR | 15..22 COMMAND CONSOLE | 23 frame | 24 footer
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
    mov dl, 71
    mov si, offset hdr_run
    mov bl, ATTR_HDR_OK
    call print_at

    ; ---- footer bar, row 24 ----
    mov bl, ATTR_HEADER
    mov dh, 24
    call fill_row
    mov dl, 1
    mov si, offset foot_txt
    call print_at

    ; ---- TASK MANAGER box: rows 2..8, cols 2..77 ----
    mov dh, 2
    mov dl, 2
    mov ch, 7
    mov cl, 76
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 2
    mov dl, 4
    mov si, offset ttl_tm
    call print_at
    mov dh, 3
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
    mov dl, 58
    mov si, offset tm_h_sp
    call print_at
    mov bl, ATTR_NORMAL     ; task names (ID/state/runs/SP: refresh_panels)
    mov dl, 9
    mov dh, 4
    mov si, offset nm_cnt
    call print_at
    mov dh, 5
    mov si, offset nm_spn
    call print_at
    mov dh, 6
    mov si, offset nm_kbd
    call print_at
    mov dh, 7
    mov si, offset nm_mon
    call print_at

    ; ---- LIVE TASK DISPLAY box: rows 9..14, cols 2..38 ----
    mov dh, 9
    mov dl, 2
    mov ch, 6
    mov cl, 37
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 9
    mov dl, 4
    mov si, offset ttl_live
    call print_at
    mov bl, ATTR_LABEL
    mov dl, 4
    mov dh, 10
    mov si, offset lv_cnt
    call print_at
    mov dh, 11
    mov si, offset lv_spn
    call print_at
    mov dh, 12
    mov si, offset lv_key
    call print_at

    ; ---- SYSTEM MONITOR box: rows 9..14, cols 41..77 ----
    mov dh, 9
    mov dl, 41
    mov ch, 6
    mov cl, 37
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 9
    mov dl, 43
    mov si, offset ttl_mon
    call print_at
    mov bl, ATTR_LABEL
    mov dl, 43
    mov dh, 10
    mov si, offset mn_sch
    call print_at
    mov dh, 11
    mov si, offset mn_dsp
    call print_at
    mov dh, 12
    mov si, offset mn_ctx
    call print_at
    mov dh, 13
    mov si, offset mn_tick
    call print_at
    mov bl, ATTR_VALUE      ; the one static value
    mov dh, 10
    mov dl, 58
    mov si, offset mn_sched
    call print_at

    ; ---- COMMAND CONSOLE box: rows 15..22, cols 2..77 ----
    mov dh, 15
    mov dl, 2
    mov ch, 8
    mov cl, 76
    call draw_box
    mov bl, ATTR_TITLE
    mov dh, 15
    mov dl, 4
    mov si, offset ttl_con
    call print_at

    call show_key_status
    call con_init           ; clear output area, welcome line, prompt

    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_ui endp

; Redraw Task Manager rows and System Monitor values FROM THE TCBs.
; It runs inside the MONITOR task, so the picture is a true snapshot:
; MONITOR is RUNNING (it is drawing), the others are READY, BLOCKED
; or TERMINATED.
refresh_panels proc
    push ax
    push bx
    push cx
    push dx
    push si
    push di

    mov di, offset tcb_table
    mov dh, 4               ; first task row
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

    mov ax, [di+TCB_RUNS]   ; how many times it was dispatched
    mov dl, 44
    mov bl, ATTR_VALUE
    call print_hex_at

    mov ax, [di+TCB_SP]     ; the task's saved stack pointer
    mov dl, 58
    mov bl, ATTR_VALUE
    call print_hex_at

    add di, TCB_SIZE
    inc dh
    loop rp_row

    mov bl, ATTR_VALUE
    mov dl, 58
    mov ax, dispatch_count
    mov dh, 11
    call print_hex_at
    mov ax, ctx_switches
    mov dh, 12
    call print_hex_at
    mov ax, now_tick
    mov dh, 13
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
; MODULE 7 - TASKS
; Each task is an ENDLESS LOOP that does a little work and then
; calls yield. It never returns. It may use any register freely:
; yield saves all of them and gives them back unchanged.
; ==========================================================
task_counter proc
tc_loop:
    mov si, offset last_counter     ; work only once per COUNTER_TICKS
    mov cx, COUNTER_TICKS
    call timer_due
    jnc tc_yield
    inc counter_val
    mov ax, counter_val
    mov dh, 10
    mov dl, 15
    mov bl, ATTR_VALUE
    call print_hex_at
tc_yield:
    call yield
    jmp tc_loop
task_counter endp

task_spinner proc
ts_loop:
    mov si, offset last_spin        ; step only once per SPIN_TICKS
    mov cx, SPIN_TICKS
    call timer_due
    jnc ts_yield
    mov bx, spin_idx
    and bx, 0003h
    mov al, spin_chars[bx]
    inc spin_idx
    mov bh, ATTR_SPIN
    mov dh, 11
    mov dl, 15
    call put_cell
ts_yield:
    call yield
    jmp ts_loop
task_spinner endp

; The KEYBOARD task is now the SHELL front end. It handles ONE key per
; turn (never blocks) and then yields, so the other tasks keep running
; while the user types.
;   ESC        -> exit the OS            Enter     -> run the command
;   Backspace  -> delete last char       20h..7Eh  -> append (UPPER-cased)
task_keyboard proc
tk_loop:
    mov ah, 01h             ; peek: ZF=1 -> no key waiting (never blocks)
    int 16h
    jz tk_yield
    mov ah, 00h             ; consume it (returns at once)
    int 16h                 ; AL = ASCII
    mov last_key, al
    call show_key_status
    cmp al, 1bh
    jne tk_not_esc
    mov exit_flag, 1
    jmp short tk_yield
tk_not_esc:
    cmp al, 0dh
    jne tk_not_cr
    call process_command
    jmp short tk_yield
tk_not_cr:
    cmp al, 08h
    jne tk_not_bs
    cmp cmd_len, 0          ; nothing to delete
    je tk_yield
    dec cmd_len
    call draw_prompt
    jmp short tk_yield
tk_not_bs:
    cmp al, 20h             ; ignore control and extended keys
    jb tk_yield
    cmp al, 7eh
    ja tk_yield
    cmp cmd_len, CMD_MAX    ; line is full: ignore the key
    jae tk_yield
    cmp al, 'a'             ; fold lower case to upper case
    jb tk_store
    cmp al, 'z'
    ja tk_store
    sub al, 20h
tk_store:
    mov bl, cmd_len
    xor bh, bh
    mov cmd_buf[bx], al
    inc cmd_len
    call draw_prompt
tk_yield:
    call yield
    jmp tk_loop
task_keyboard endp

task_monitor proc
tm_loop:
    mov si, offset last_ui          ; redraw once per UI_TICKS
    mov cx, UI_TICKS
    call timer_due
    jnc tm_yield
    call refresh_panels
tm_yield:
    call yield
    jmp tm_loop
task_monitor endp

; Draw last_key as hex plus a printable character.
show_key_status proc
    push ax
    push bx
    push dx
    mov al, last_key
    xor ah, ah
    mov dh, 12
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
    mov dh, 12
    mov dl, 21
    call put_cell
    pop dx
    pop bx
    pop ax
    ret
show_key_status endp

; ==========================================================
; MODULE 7B - COMMAND SHELL
; Runs INSIDE the keyboard task. Nothing here ever calls yield,
; so one command always runs to completion (a few ms) and the
; cooperative scheduler is never disturbed.
; ==========================================================

; ----------------------------------------------------------
; Console output primitives. The output area is rows OUT_TOP..OUT_BOT,
; columns 3..76 (inside the box). (con_row, con_col) is the cursor.
; "New line" is LAZY: con_nl only sets con_nlp; the row really
; advances (or the area scrolls) when the NEXT character is written.
; This way the last printed line is never pushed off by an empty line.
; ----------------------------------------------------------

; Clear the inside of ONE screen row (cols 3..76). Input: DH = row.
clear_row_interior proc
    push ax
    push cx
    push dx
    push di
    push es
    mov dl, 3
    call calc_offset
    mov ax, 0b800h
    mov es, ax
    mov ax, ATTR_BG*256+20h         ; blank cell, box background colour
    mov cx, 74
    cld
    rep stosw
    pop es
    pop di
    pop dx
    pop cx
    pop ax
    ret
clear_row_interior endp

; Scroll the output area up by one row (row OUT_TOP is lost, the
; bottom row becomes empty). Only columns 3..76 move: the box
; borders stay where they are.
con_scroll proc
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push ds
    push es
    mov ax, 0b800h
    mov ds, ax                      ; source = video memory
    mov es, ax                      ; destination = video memory
    mov si, (OUT_TOP+1)*160 + 3*2
    mov di, OUT_TOP*160 + 3*2
    mov bx, OUT_BOT-OUT_TOP         ; number of rows to move
    cld
cs_row:
    mov cx, 74
    rep movsw
    add si, 160-148                 ; to the same column of the next row
    add di, 160-148
    dec bx
    jnz cs_row
    pop es
    pop ds                          ; our variables are reachable again
    mov dh, OUT_BOT
    call clear_row_interior
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
con_scroll endp

; Really move to the next output row (scrolling if on the last one).
con_advance proc
    cmp con_row, OUT_BOT
    jb ca_inc
    call con_scroll
    ret
ca_inc:
    inc con_row
    ret
con_advance endp

; Perform a pending new line, if any. Preserves all registers.
con_sync proc
    cmp con_nlp, 0
    je cy_done
    mov con_nlp, 0
    call con_advance
cy_done:
    ret
con_sync endp

; End the current output line.
con_nl proc
    mov con_nlp, 1
    mov con_col, OUT_COL
    ret
con_nl endp

; Write one character at the console cursor. AL = char, BL = attribute.
; Text beyond OUT_MAXCOL is clipped (never touches the box border).
con_putc proc
    push bx
    push dx
    call con_sync
    cmp con_col, OUT_MAXCOL
    ja cp_clip
    mov bh, bl                      ; put_cell wants the attribute in BH
    mov dh, con_row
    mov dl, con_col
    call put_cell
    inc con_col
cp_clip:
    pop dx
    pop bx
    ret
con_putc endp

; Write a '$'-terminated string. SI = string, BL = attribute.
con_puts proc
    push ax
    push si
cps_loop:
    mov al, [si]
    cmp al, '$'
    je cps_done
    call con_putc
    inc si
    jmp cps_loop
cps_done:
    pop si
    pop ax
    ret
con_puts endp

; String + end of line. SI = string, BL = attribute.
con_line proc
    call con_puts
    call con_nl
    ret
con_line endp

; Error line in ATTR_ERR. SI = string.
con_err proc
    push bx
    mov bl, ATTR_ERR
    call con_line
    pop bx
    ret
con_err endp

; AX as 4 hex digits plus 'h'. BL = attribute.
con_hex proc
    push ax
    push dx
    call con_sync
    mov dh, con_row
    mov dl, con_col
    call print_hex_at
    add con_col, 4
    mov al, 'h'
    call con_putc
    pop dx
    pop ax
    ret
con_hex endp

; Task name WITHOUT the padding spaces, in ATTR_VALUE. AL = task index.
con_task_name proc
    push ax
    push bx
    push si
    xor ah, ah
    mov si, ax
    shl si, 1
    mov si, name_tbl[si]
    mov bl, ATTR_VALUE
ctn_loop:
    mov al, [si]
    cmp al, ' '
    je ctn_done
    cmp al, '$'
    je ctn_done
    call con_putc
    inc si
    jmp ctn_loop
ctn_done:
    pop si
    pop bx
    pop ax
    ret
con_task_name endp

; State text of a TCB in its colour. DI = TCB address.
con_state_text proc
    push ax
    push bx
    push si
    mov al, [di+TCB_STATE]
    xor ah, ah
    mov si, ax
    mov bl, state_attr[si]
    shl si, 1
    mov si, state_str[si]
    call con_puts
    pop si
    pop bx
    pop ax
    ret
con_state_text endp

; Empty the output area and put the cursor on its first line.
con_clear proc
    push cx
    push dx
    mov dh, OUT_TOP
    mov cx, OUT_BOT-OUT_TOP+1
cc_loop:
    call clear_row_interior
    inc dh
    loop cc_loop
    mov con_row, OUT_TOP
    mov con_col, OUT_COL
    mov con_nlp, 0
    pop dx
    pop cx
    ret
con_clear endp

; First-time console set-up: empty output area, welcome line, prompt.
con_init proc
    push bx
    push si
    call con_clear
    mov bl, ATTR_VALUE
    mov si, offset s_welcome
    call con_line
    call draw_prompt
    pop si
    pop bx
    ret
con_init endp

; Redraw the prompt row: "OS> ", the typed text and a "_" cursor.
draw_prompt proc
    push ax
    push bx
    push cx
    push dx
    push si
    mov dh, PROMPT_ROW
    call clear_row_interior
    mov dl, OUT_COL
    mov si, offset s_prompt
    mov bl, ATTR_TITLE
    call print_at
    mov si, offset cmd_buf
    mov cl, cmd_len
    xor ch, ch
    mov dl, OUT_COL+4               ; text starts right after "OS> "
    mov bh, ATTR_NORMAL
    jcxz dp_cursor                  ; empty line: only the cursor
dp_loop:
    mov al, [si]
    call put_cell
    inc si
    inc dl
    loop dp_loop
dp_cursor:
    mov al, '_'
    mov bh, ATTR_VALUE
    call put_cell
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
draw_prompt endp

; ----------------------------------------------------------
; Command line processing
; ----------------------------------------------------------

; Print "OS> <command>" as a line of the output area.
con_echo proc
    push ax
    push bx
    push cx
    push si
    mov bl, ATTR_TITLE
    mov si, offset s_prompt
    call con_puts
    mov si, offset cmd_buf
    mov cl, cmd_len
    xor ch, ch
    mov bl, ATTR_NORMAL
    jcxz ce_done
ce_loop:
    mov al, [si]
    call con_putc
    inc si
    loop ce_loop
ce_done:
    call con_nl
    pop si
    pop cx
    pop bx
    pop ax
    ret
con_echo endp

; SI -> first character that is not a space (stops at the 0 byte).
skip_spaces proc
ss_loop:
    cmp byte ptr [si], ' '
    jne ss_done
    inc si
    jmp ss_loop
ss_done:
    ret
skip_spaces endp

; SI -> first space or 0 byte at/after SI (the end of a word).
find_word_end proc
    push ax
fw_loop:
    mov al, [si]
    cmp al, 0
    je fw_done
    cmp al, ' '
    je fw_done
    inc si
    jmp fw_loop
fw_done:
    pop ax
    ret
find_word_end endp

; Split cmd_buf into the command word and the argument, IN PLACE:
; a 0 byte is written after each word, so both become 0-terminated
; strings. Output: cmd_ptr, arg_ptr (0 = no argument). CF=1 when the
; line is empty (only spaces). Extra words after the argument are ignored.
parse_command proc
    push si
    mov si, offset cmd_buf
    call skip_spaces
    cmp byte ptr [si], 0
    je pm_empty
    mov cmd_ptr, si
    mov arg_ptr, 0
    call find_word_end
    cmp byte ptr [si], 0            ; the line ended right after the word
    je pm_ok
    mov byte ptr [si], 0            ; end the command word here
    inc si
    call skip_spaces
    cmp byte ptr [si], 0            ; only trailing spaces: no argument
    je pm_ok
    mov arg_ptr, si
    call find_word_end
    mov byte ptr [si], 0            ; end the argument word
pm_ok:
    clc
    jmp short pm_done
pm_empty:
    stc
pm_done:
    pop si
    ret
parse_command endp

; Compare two 0-terminated strings. SI = typed word, DI = table name.
; Output: ZF=1 when equal. All registers preserved (except flags).
compare_command proc
    push ax
    push si
    push di
cm_loop:
    mov al, [si]
    cmp al, [di]
    jne cm_done                     ; different: ZF=0
    cmp al, 0                       ; same char; was it the terminator?
    je cm_done                      ; yes: equal, ZF=1
    inc si
    inc di
    jmp cm_loop
cm_done:
    pop di                          ; POP does not change the flags
    pop si
    pop ax
    ret
compare_command endp

; Look the command word up in cmd_table and call its handler.
execute_command proc
    push bx
    push cx
    push si
    push di
    mov bx, offset cmd_table
    mov cx, NUM_CMDS
ec_next:
    mov di, [bx]                    ; name of this entry
    mov si, cmd_ptr
    call compare_command
    je ec_found
    add bx, 4                       ; next entry (name + handler = 4 bytes)
    loop ec_next
    mov si, offset e_unknown
    call con_err
    jmp short ec_done
ec_found:
    call word ptr [bx+2]            ; indirect call of the handler
ec_done:
    pop di
    pop si
    pop cx
    pop bx
    ret
execute_command endp

; Enter was pressed: echo, parse, execute, new prompt.
process_command proc
    push ax
    push bx
    cmp cmd_len, 0
    je pc_done                      ; nothing typed
    call con_echo
    mov bl, cmd_len
    xor bh, bh
    mov cmd_buf[bx], 0              ; terminate the line
    call parse_command
    jc pc_done                      ; only spaces
    call execute_command
pc_done:
    mov cmd_len, 0
    call draw_prompt
    pop bx
    pop ax
    ret
process_command endp

; Read and CHECK the task id argument.
; Output: CF=0, AL = id (0..NUM_TASKS-1)      -> ok
;         CF=1, an error line was printed     -> caller just returns
; The argument must be exactly ONE decimal digit below NUM_TASKS, so no
; value can ever index outside tcb_table.
validate_task_id proc
    push bx
    push si
    mov si, arg_ptr
    or si, si
    jnz vt_have
    mov si, offset e_noid
    jmp short vt_error
vt_have:
    cmp byte ptr [si+1], 0          ; more than one character -> invalid
    jne vt_bad
    mov al, [si]
    sub al, '0'                     ; chars below '0' wrap to a big value
    cmp al, NUM_TASKS
    jae vt_bad                      ; unsigned compare: 4..255 rejected
    pop si
    pop bx
    clc
    ret
vt_bad:
    mov si, offset e_badid
vt_error:
    call con_err
    pop si
    pop bx
    stc
    ret
validate_task_id endp

; Print "[OK] <NAME><suffix>". CL = task id, SI = suffix text.
report_ok proc
    push ax
    push bx
    push si
    mov bl, ATTR_VALUE
    mov si, offset s_ok
    call con_puts
    mov al, cl
    call con_task_name
    pop si                          ; the suffix again
    push si
    mov bl, ATTR_VALUE
    call con_line
    pop si
    pop bx
    pop ax
    ret
report_ok endp

; ----------------------------------------------------------
; The commands. Each handler prints its result with the con_xxx
; routines and returns; it may use any register it saves itself.
; ----------------------------------------------------------
cmd_help proc
    push bx
    push si
    mov bl, ATTR_TITLE
    mov si, offset s_hp0
    call con_line
    mov bl, ATTR_NORMAL
    mov si, offset s_hp1
    call con_line
    mov si, offset s_hp2
    call con_line
    mov si, offset s_hp3
    call con_line
    pop si
    pop bx
    ret
cmd_help endp

; One line per task, read from the real TCBs.
cmd_tasks proc
    push ax
    push bx
    push cx
    push si
    push di
    mov bl, ATTR_TITLE
    mov si, offset s_thdr
    call con_line
    mov di, offset tcb_table
    mov cx, NUM_TASKS
ct_row:
    mov al, [di+TCB_ID]
    add al, '0'
    mov bl, ATTR_NORMAL
    call con_putc                   ; ID
    mov con_col, 9
    mov al, [di+TCB_ID]
    xor ah, ah
    mov si, ax
    shl si, 1
    mov si, name_tbl[si]
    call con_puts                   ; NAME (padded to 10)
    mov con_col, 20
    call con_state_text             ; STATE, coloured
    call con_nl
    add di, TCB_SIZE
    loop ct_row
    pop di
    pop si
    pop cx
    pop bx
    pop ax
    ret
cmd_tasks endp

; Kernel counters (all of them really maintained by the code).
cmd_status proc
    push ax
    push bx
    push si
    mov bl, ATTR_LABEL
    mov si, offset s_sys
    call con_puts
    mov bl, ATTR_VALUE
    mov si, offset hdr_run
    call con_puts
    mov con_col, 40
    mov bl, ATTR_LABEL
    mov si, offset s_tot
    call con_puts
    mov al, NUM_TASKS+'0'
    mov bl, ATTR_VALUE
    call con_putc
    call con_nl

    mov bl, ATTR_LABEL
    mov si, offset s_dsp
    call con_puts
    mov ax, dispatch_count
    mov bl, ATTR_VALUE
    call con_hex
    mov con_col, 40
    mov bl, ATTR_LABEL
    mov si, offset s_ctx
    call con_puts
    mov ax, ctx_switches
    mov bl, ATTR_VALUE
    call con_hex
    call con_nl

    mov bl, ATTR_LABEL
    mov si, offset s_cur
    call con_puts
    mov al, current_task
    cmp al, NUM_TASKS
    jae cs_none
    call con_task_name
    jmp short cs_tick
cs_none:
    mov al, '-'
    mov bl, ATTR_VALUE
    call con_putc
cs_tick:
    mov con_col, 40
    mov bl, ATTR_LABEL
    mov si, offset s_tick
    call con_puts
    mov ax, now_tick
    mov bl, ATTR_VALUE
    call con_hex
    call con_nl
    pop si
    pop bx
    pop ax
    ret
cmd_status endp

; INFO <id>: every field comes from that task's TCB.
cmd_info proc
    push ax
    push bx
    push cx
    push si
    push di
    call validate_task_id
    jnc ci_continue
jmp ci_done

ci_continue:
    mov cl, al                      ; CL = id
    call tcb_address
    mov di, bx                      ; DI = TCB

    mov bl, ATTR_LABEL              ; line 1: id and name
    mov si, offset s_iid
    call con_puts
    mov al, [di+TCB_ID]
    add al, '0'
    mov bl, ATTR_VALUE
    call con_putc
    mov con_col, 26
    mov bl, ATTR_LABEL
    mov si, offset s_iname
    call con_puts
    mov al, cl
    call con_task_name
    call con_nl

    mov bl, ATTR_LABEL              ; line 2: state and runs
    mov si, offset s_istate
    call con_puts
    call con_state_text
    mov con_col, 26
    mov bl, ATTR_LABEL
    mov si, offset s_iruns
    call con_puts
    mov ax, [di+TCB_RUNS]
    mov bl, ATTR_VALUE
    call con_hex
    call con_nl

    mov bl, ATTR_LABEL              ; line 3: saved stack
    mov si, offset s_iss
    call con_puts
    mov ax, [di+TCB_SS]
    mov bl, ATTR_VALUE
    call con_hex
    mov con_col, 26
    mov bl, ATTR_LABEL
    mov si, offset s_isp
    call con_puts
    mov ax, [di+TCB_SP]
    mov bl, ATTR_VALUE
    call con_hex
    call con_nl

    cmp byte ptr [di+TCB_STATE], ST_RUNNING
    jne ci_done                     ; line 4 only for the RUNNING task
    mov bl, ATTR_TITLE
    mov si, offset s_inote
    call con_line
ci_done:
    pop di
    pop si
    pop cx
    pop bx
    pop ax
    ret
cmd_info endp

; PAUSE <id>: READY/RUNNING -> BLOCKED. The shell task is protected.
cmd_pause proc
    push ax
    push bx
    push cx
    push si
    call validate_task_id
    jc cpz_done
    cmp al, IDX_KEYBOARD
    je cpz_prot
    mov cl, al
    call tcb_address
    mov al, [bx+TCB_STATE]
    cmp al, ST_TERMINATED
    je cpz_term
    cmp al, ST_BLOCKED
    je cpz_already
    mov byte ptr [bx+TCB_STATE], ST_BLOCKED
    mov si, offset s_paused
    call report_ok
    call refresh_panels             ; show the new state at once
    jmp short cpz_done
cpz_prot:
    mov si, offset e_prot
    jmp short cpz_err
cpz_term:
    mov si, offset e_term
    jmp short cpz_err
cpz_already:
    mov si, offset e_already
cpz_err:
    call con_err
cpz_done:
    pop si
    pop cx
    pop bx
    pop ax
    ret
cmd_pause endp

; RESUME <id>: only BLOCKED -> READY.
cmd_resume proc
    push ax
    push bx
    push cx
    push si
    call validate_task_id
    jc crz_done
    mov cl, al
    call tcb_address
    mov al, [bx+TCB_STATE]
    cmp al, ST_TERMINATED
    je crz_term
    cmp al, ST_BLOCKED
    jne crz_trans                   ; READY/RUNNING: nothing to resume
    mov byte ptr [bx+TCB_STATE], ST_READY
    mov si, offset s_resumed
    call report_ok
    call refresh_panels
    jmp short crz_done
crz_term:
    mov si, offset e_term
    jmp short crz_err
crz_trans:
    mov si, offset e_trans
crz_err:
    call con_err
crz_done:
    pop si
    pop cx
    pop bx
    pop ax
    ret
cmd_resume endp

; KILL <id>: any non-terminated task -> TERMINATED (final).
; The shell task cannot be killed: nobody could type commands any more.
cmd_kill proc
    push ax
    push bx
    push cx
    push si
    call validate_task_id
    jc ckz_done
    cmp al, IDX_KEYBOARD
    je ckz_prot
    mov cl, al
    call tcb_address
    cmp byte ptr [bx+TCB_STATE], ST_TERMINATED
    je ckz_term
    mov byte ptr [bx+TCB_STATE], ST_TERMINATED
    mov si, offset s_killed
    call report_ok
    call refresh_panels
    jmp short ckz_done
ckz_prot:
    mov si, offset e_prot
    jmp short ckz_err
ckz_term:
    mov si, offset e_term
ckz_err:
    call con_err
ckz_done:
    pop si
    pop cx
    pop bx
    pop ax
    ret
cmd_kill endp

; CLEAR: only the output area (the other panels are not touched).
cmd_clear proc
    call con_clear
    ret
cmd_clear endp

; EXIT: same flag ESC sets; main notices it after this dispatch.
cmd_exit proc
    mov exit_flag, 1
    ret
cmd_exit endp

; ==========================================================
; MODULE 8 - ANIMATED OUTER BORDER
; ==========================================================
border_step_delay proc
    push ax
    inc bsd_count
    mov al, bsd_count
    cmp al, BORDER_CELLS_PER_TICK
    jb bsd_done
    mov bsd_count, 0
    call wait_next_tick     ; speed no longer depends on the CPU
bsd_done:
    pop ax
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
