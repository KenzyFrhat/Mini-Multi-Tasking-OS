# Mini Multi-Tasking OS

A miniature operating system developed in **8086 Assembly Language**, featuring cooperative multitasking, task management, and a DOS-style text interface.

## Features

- **Cooperative Round-Robin Scheduler** for coordinating task execution.
- **Task Manager** for monitoring task states, run counts, and saved stack pointers.
- **Task Control** through commands to pause, resume, inspect, and terminate tasks.
- **Live Task Display** for the Counter, Spinner, and Keyboard tasks.
- **System Monitoring** for dispatches, context switches, and timer ticks.
- **Command Shell** with commands such as `HELP`, `TASKS`, `STATUS`, `INFO`, `PAUSE`, `RESUME`, `KILL`, `CLEAR`, and `EXIT`.

## Screenshots

### System Interface

The main interface brings task management, live task output, system metrics, and the command shell together.

![Main system interface](assets/System-Interface.png)

### Task Information

Inspect an individual task, including its state, total runs, and saved execution context.

![Task information](assets/Task-Information.png)

### Task Control

Pause and terminate tasks using the command shell, with status feedback shown in the console.

![Task control](assets/Task-Control.png)

### System Status

View system-wide information, including the current task, total tasks, dispatch count, context switches, and system tick.

![System status](assets/System-Status.png)

## Technologies

- Intel 8086 Assembly Language
- GUI Turbo Assembler (TASM)

## Project Goal

To explore core operating-system concepts at a low level through practical implementation of task scheduling, execution-context management, task control, and runtime monitoring.
