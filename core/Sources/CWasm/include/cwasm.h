/* 编成 wasm 时，把 edu.h 的接口换成只传数字和内存位置的样子，供 windows/bridge.c 再接回去。别的系统上是空的 */
#pragma once
void cwasm_link(void);
