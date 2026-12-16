// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef DevelopmentInputScope_h
#define DevelopmentInputScope_h
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// Pure lexical matcher used by the production opener and portable tests.
/// Accepts only the specified guest prefix or that caller's routed host anchor.
/// Normalizes only the system /var <-> /private/var alias; never resolves input
/// symlinks or dot components. On error returns -1 and sets errno.
int minis_dev_input_relative(const char *argument, const char *guest_anchor,
                             const char *host_anchor, char *relative, size_t capacity);
/// The three roots are TRUSTED router/library snapshots, never CLI arguments.
/// Opens below canonical app Library, walking every routed/session component
/// with openat(O_NOFOLLOW); never falls back to Documents/fakefs/global roots.
int minis_dev_open_routed_input(const char *argument, const char *library_root,
                                const char *workspace_anchor, const char *attachments_anchor,
                                uint64_t maximum_bytes);
/// All four anchors are captured from the SAME authenticated session router.
/// No global, other-session, secret configuration or external mount fallback.
int minis_dev_open_session_input(const char *argument, const char *library_root,
                                 const char *workspace_anchor, const char *attachments_anchor,
                                 const char *offloads_anchor, const char *browser_anchor,
                                 uint64_t maximum_bytes);

/// One global READ-ONLY root: the guest prefix the caller may name
/// ("/var/minis/shared") and the host directory the app resolved for it. A
/// NULL host means the root is absent right now (a missing app directory, a
/// mount that is not active) and that root is skipped. One entry per external
/// mount is required so a mount name is never resolved through the fakefs
/// symlink that /var/minis/mounts/<name> is.
typedef struct minis_dev_readonly_root {
    const char *guest;
    const char *host;
} minis_dev_readonly_root;

/// Opens an existing file under one of the global read-only roots — the app's
/// shared/memory/skills storage and the user's mounted folders — and returns a
/// read-only descriptor. Never creates, truncates, renames or deletes, never
/// copies the file, never follows a link at any depth, and refuses ".", "..",
/// absolute re-entry, hidden components, directories, FIFOs, devices and
/// multi-link files. Roots must be trusted snapshots and may not name a
/// per-chat bucket. On error returns -1 and sets errno (EACCES/ENOENT/EFBIG/…).
int minis_dev_open_readonly_input(const char *argument,
                                  const minis_dev_readonly_root *roots,
                                  size_t root_count,
                                  uint64_t maximum_bytes);
#ifdef __cplusplus
}
#endif
#endif
