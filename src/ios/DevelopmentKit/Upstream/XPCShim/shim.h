// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio. See LICENSE.Apelin.
#pragma once

// The SDK's own constants, handed to Swift as functions. See module.modulemap
// for why they cannot be named directly in Swift. Nothing is defined here;
// every body is an SDK macro, and every symbol behind them is in libSystem on
// every iOS that has XPC at all.
//
// Keep only the ones the project uses — an accessor nobody calls is a line to
// maintain — and add one when a call site needs it.

#include <xpc/xpc.h>

static inline xpc_type_t app_xpc_type_array(void) { return XPC_TYPE_ARRAY; }
static inline xpc_type_t app_xpc_type_bool(void) { return XPC_TYPE_BOOL; }
static inline xpc_type_t app_xpc_type_connection(void) { return XPC_TYPE_CONNECTION; }
static inline xpc_type_t app_xpc_type_dictionary(void) { return XPC_TYPE_DICTIONARY; }
static inline xpc_type_t app_xpc_type_error(void) { return XPC_TYPE_ERROR; }
static inline xpc_type_t app_xpc_type_fd(void) { return XPC_TYPE_FD; }

// [T-webkit-xpc-domain] 建一条到普通 XPC service 的连接（按服务名，不是 mach service）。
// 给 WebContent 域探针用：iOS 16 的 WebKit 就是用这个函数按名字拉起网页进程的。
// 返回类型标 _Nullable：SDK 里 xpc_connection_create 声明为不可空，Swift 会因此
// 拒绝 `guard let`；这里如实标出它可能为 NULL，调用点才能判空。
static inline xpc_connection_t _Nullable app_xpc_connection_create(const char* _Nullable name)
{
    return xpc_connection_create(name, NULL);
}
