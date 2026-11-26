# 0005. Intel/AMD only until 1.0-beta

- Status: accepted
- Date: 2026-11-27

## Context
Wayland compositors behave very differently across GPU drivers, and NVIDIA's
proprietary stack is the most common source of compositor bugs.

## Decision
Officially support Intel and AMD graphics only until the 1.0 beta.

## Consequences
Smaller test matrix and fewer unreproducible bugs; NVIDIA users can try it
but issues are labelled `unsupported-hw`.
