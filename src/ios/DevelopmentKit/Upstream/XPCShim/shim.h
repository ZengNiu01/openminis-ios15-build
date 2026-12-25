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

#include <stdbool.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <xpc/xpc.h>

static inline xpc_type_t app_xpc_type_array(void) { return XPC_TYPE_ARRAY; }
static inline xpc_type_t app_xpc_type_bool(void) { return XPC_TYPE_BOOL; }
static inline xpc_type_t app_xpc_type_connection(void) { return XPC_TYPE_CONNECTION; }
static inline xpc_type_t app_xpc_type_dictionary(void) { return XPC_TYPE_DICTIONARY; }
static inline xpc_type_t app_xpc_type_error(void) { return XPC_TYPE_ERROR; }
static inline xpc_type_t app_xpc_type_fd(void) { return XPC_TYPE_FD; }

// [T-webkit-xpc-domain] 精确判定错误对象的种类，替代"解析 xpc_copy_description
// 的文本"。后者是给人看的本地化描述，中文系统上根本不是 "Connection invalid"，
// `contains("invalid")` 会判错。
// 返回 0=连接失效（本域查不到该服务）, 1=连接被中断（服务存在但断开）, 2=其它错误。
static inline int app_xpc_error_kind(xpc_object_t _Nullable object)
{
    if (object == XPC_ERROR_CONNECTION_INVALID) return 0;
    if (object == XPC_ERROR_CONNECTION_INTERRUPTED) return 1;
    return 2;
}

// 把错误对象的描述拷进 buffer（截断到 size），返回 false 表示没有可读描述。
// 在 C 里做，因为 Swift 侧 xpc_copy_description 的返回值既不是可选类型，
// 也可能在失败时给 NULL —— 直接 String(cString:) 会崩。
static inline bool app_xpc_describe(xpc_object_t _Nullable object,
                                    char* _Nonnull buffer, size_t size)
{
    if (object == NULL || buffer == NULL || size == 0) return false;
    char* text = xpc_copy_description(object);
    if (text == NULL) return false;
    // 用 snprintf 而不是 strlcpy：后者不是 ISO C，某些工具链/头文件里没有声明。
    snprintf(buffer, size, "%s", text);
    free(text);
    return true;
}

// [T-webkit-xpc-domain] 建一条到普通 XPC service 的连接（按服务名，不是 mach service）。
// 给 WebContent 域探针用：iOS 16 的 WebKit 就是用这个函数按名字拉起网页进程的。
// 返回类型标 _Nullable：SDK 里 xpc_connection_create 声明为不可空，Swift 会因此
// 拒绝 `guard let`；这里如实标出它可能为 NULL，调用点才能判空。
static inline xpc_connection_t _Nullable app_xpc_connection_create(const char* _Nullable name)
{
    return xpc_connection_create(name, NULL);
}
