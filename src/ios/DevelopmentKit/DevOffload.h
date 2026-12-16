// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef DevOffload_h
#define DevOffload_h
#include "MinisDevOffload.h"
#include "DevelopmentInputScope.h"
#ifdef __cplusplus
extern "C" {
#endif
/// Canonical integration entry point; register once from ISHKernel.
void dev_offload_register(void);
#ifdef __cplusplus
}
#endif
#endif
