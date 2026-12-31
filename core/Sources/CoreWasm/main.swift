import CoreAPI
import CWasm

// 编成 wasm 供 windows/build.sh 翻成 DLL。这里只是把两边连在一起，函数都在 CWasm/shim.c
cwasm_link()
