# Design and Integration of a 5-Stage RISC-V (RV32I) Processor with a Spiking Neural Network Accelerator

This project presents the design and integration of a 5-stage pipelined RISC-V (RV32I) processor with a memory-mapped Spiking Neural Network (SNN) accelerator using Verilog HDL. The system demonstrates a complete SoC-style architecture where a general-purpose processor interacts with a specialized hardware accelerator through a shared memory interface. The SNN accelerator implements Leaky Integrate-and-Fire (LIF) neurons using fixed-point arithmetic (Q8.8), enabling efficient neuromorphic computation. The design is verified using a comprehensive testbench with CPI tracking and performance analysis, showcasing both functional correctness and architectural efficiency.

Objectives:

Design a 5-stage pipelined RISC-V processor (RV32I)

Implement hazard detection and forwarding mechanisms

Integrate a hardware SNN accelerator using memory-mapped I/O

Model LIF neurons using fixed-point arithmetic

Perform system-level verification and performance analysis


System Architecture:

<img width="1536" height="1024" alt="ChatGPT Image Mar 24, 2026, 06_34_06 PM" src="https://github.com/user-attachments/assets/a7fd39f5-ca55-44d4-bfa3-81a014de57e8" />

The system consists of three major components:

1. RISC-V Processor (RV32I)

5-stage pipeline:

IF → ID → EX → MEM → WB

Register file (32 × 32-bit)

ALU supporting arithmetic and logical operations

Immediate generator and control unit

2. SNN Accelerator

Memory-mapped at: 0x1000_0000

Implements LIF neurons (Q8.8 fixed-point)

Supports input current injection and spike generation

3. Memory System

Instruction memory

Data memory

Shared interface with accelerator

CPU–Accelerator Integration

The SNN accelerator is accessed via memory-mapped I/O, enabling the processor to:

Configure neuron inputs

Enable/disable computation

Read spike outputs and membrane potential

SNN Accelerator Details

LIF Neuron Model

Threshold: 1.0 (256 in Q8.8)

Leak factor: 0.9 (~230/256)

Fixed-point arithmetic for efficient hardware implementation

Memory Map

Address Offset	Description
0x00	Control Register (Enable / Reset)
0x04–0x10	Input Current (Neuron 0–3)
0x14	Spike Output
0x18–0x1C	Membrane Potential


 Performance Analysis

The processor achieves:

- CPI: ~1.20  
- IPC: ~0.83  
- Pipeline efficiency: ~83%  

 Observations
- No load-use hazards due to effective forwarding  
- Branch penalty ~16.6% due to control hazards  
- Minor discrepancy observed in JAL control flow handling  

 Known Issue
- JAL instruction results in slight PC offset (0x34 vs expected 0x30)  
- Indicates pipeline control alignment issue in branch/jump logic  

 Insight
This highlights the complexity of control hazard handling in pipelined architectures and provides scope for further optimization.





