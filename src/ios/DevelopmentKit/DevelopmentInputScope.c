// SPDX-License-Identifier: GPL-3.0-or-later
#include "DevelopmentInputScope.h"
#include <sys/stat.h>
#include <sys/types.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define DEV_PATH_LIMIT 4096
#define DEV_DEPTH_LIMIT 48

// Validate BEFORE alias normalization; /../, // and trailing slash are never
// silently standardized into an allowed path. Argument is an absolute file.
static int plain_absolute(const char *path) {
    if (!path || path[0] != '/' || strlen(path) >= DEV_PATH_LIMIT) return 0;
    const char *part = path + 1;
    unsigned depth = 0;
    for (const char *end = part; ; end++) {
        if (*end != '/' && *end != '\0') {
            if (*end == '\\') return 0;
            continue;
        }
        size_t length = (size_t)(end - part);
        if (!length || length > NAME_MAX || ++depth > DEV_DEPTH_LIMIT ||
            (length == 1 && part[0] == '.') || (length == 2 && part[0] == '.' && part[1] == '.')) return 0;
        if (*end == '\0') return 1;
        part = end + 1;
    }
}

// iOS reports both spellings via argv/F_GETPATH. No other symlink alias is
// accepted: the session path still has to match the router snapshot exactly.
static const char *var_alias(const char *path) {
    return strncmp(path, "/private/var/", 13) == 0 ? path + 8 : path;
}

static const char *tail_inside(const char *path, const char *anchor) {
    size_t length = strlen(anchor);
    return strncmp(path, anchor, length) == 0 && path[length] == '/' && path[length + 1]
        ? path + length + 1 : NULL;
}

int minis_dev_input_relative(const char *argument, const char *guest_anchor,
                             const char *host_anchor, char *relative, size_t capacity) {
    if (!plain_absolute(argument) || !plain_absolute(guest_anchor) || !plain_absolute(host_anchor) || !relative) {
        errno = EINVAL; return -1;
    }
    const char *tail = tail_inside(var_alias(argument), var_alias(host_anchor));
    if (!tail) tail = tail_inside(var_alias(argument), var_alias(guest_anchor));
    if (!tail) { errno = EACCES; return -1; }
    if (strlen(tail) + 1 > capacity) { errno = ENAMETOOLONG; return -1; }
    memcpy(relative, tail, strlen(tail) + 1);
    return 0;
}

static int open_below(int base, const char *relative) {
    char path[DEV_PATH_LIMIT];
    if (strlen(relative) >= sizeof(path)) { errno = ENAMETOOLONG; return -1; }
    strcpy(path, relative);
    int current = dup(base);
    if (current < 0) return -1;
    char *part = path;
    for (;;) {
        char *slash = strchr(part, '/');
        if (slash) *slash = '\0';
        int flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK;
        if (slash) flags |= O_DIRECTORY;
        int next = openat(current, part, flags);
        int saved = errno;
        close(current);
        if (next < 0) { errno = saved; return -1; }
        if (!slash) return next;
        current = next;
        part = slash + 1;
    }
}

static int verify_opened(int fd, const char *anchor) {
    char opened[DEV_PATH_LIMIT];
#if defined(__APPLE__)
    if (fcntl(fd, F_GETPATH, opened) != 0) return -1;
#else
    char link[64];
    snprintf(link, sizeof(link), "/proc/self/fd/%d", fd);
    ssize_t count = readlink(link, opened, sizeof(opened) - 1);
    if (count < 0) return -1;
    opened[count] = '\0';
#endif
    if (!tail_inside(var_alias(opened), var_alias(anchor))) { errno = EACCES; return -1; }
    return 0;
}

static int open_routed(const char *argument, const char *library_root,
                       const char *const *anchors, const char *const *guests,
                       size_t anchor_count, uint64_t maximum_bytes) {
    if (!plain_absolute(library_root) || !plain_absolute(argument)) { errno = EINVAL; return -1; }
    for (size_t index = 0; index < anchor_count; index++) {
        if (!plain_absolute(anchors[index])) { errno = EINVAL; return -1; }
    }
    char file[DEV_PATH_LIMIT];
    const char *anchor = NULL;
    // Match all routed host anchors before guest spellings. This also makes
    // fixtures whose trusted root happens to be under /var/minis unambiguous.
    for (size_t index = 0; index < anchor_count; index++) {
        if (!plain_absolute(argument) || !plain_absolute(anchors[index])) { errno = EINVAL; return -1; }
        const char *tail = tail_inside(var_alias(argument), var_alias(anchors[index]));
        if (tail) { anchor = anchors[index]; strcpy(file, tail); break; }
    }
    if (!anchor) for (size_t index = 0; index < anchor_count; index++) {
        if (minis_dev_input_relative(argument, guests[index], anchors[index], file, sizeof(file)) == 0) {
            anchor = anchors[index]; break;
        }
        if (errno != EACCES) return -1;
    }
    if (!anchor) { errno = EACCES; return -1; }
    const char *routed = tail_inside(var_alias(anchor), var_alias(library_root));
    if (!routed) { errno = EACCES; return -1; }
    // Resolve only the trusted app Library root. Every component below it,
    // including MinisChat/minis/<sid>/<bucket>, is opened WITHOUT following links.
    char canonical[DEV_PATH_LIMIT];
    if (!realpath(library_root, canonical)) return -1;
    char relative[DEV_PATH_LIMIT], expected[DEV_PATH_LIMIT];
    if (snprintf(relative, sizeof(relative), "%s/%s", routed, file) >= (int)sizeof(relative) ||
        snprintf(expected, sizeof(expected), "%s/%s", canonical, routed) >= (int)sizeof(expected)) {
        errno = ENAMETOOLONG; return -1;
    }
    int root = open(canonical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (root < 0) return -1;
    int fd = open_below(root, relative);
    int saved = errno;
    close(root);
    if (fd < 0) { errno = saved; return -1; }
    struct stat metadata;
    if (fstat(fd, &metadata) != 0 || verify_opened(fd, expected) != 0) {
        saved = errno; close(fd); errno = saved; return -1;
    }
    if (!S_ISREG(metadata.st_mode) || metadata.st_nlink != 1 || metadata.st_size < 0) {
        close(fd); errno = EACCES; return -1;
    }
    if ((uint64_t)metadata.st_size > maximum_bytes) { close(fd); errno = EFBIG; return -1; }
    return fd;
}

// Keep the two-bucket ABI for existing clients and portable fixtures.
int minis_dev_open_routed_input(const char *argument, const char *library_root,
                                const char *workspace_anchor, const char *attachments_anchor,
                                uint64_t maximum_bytes) {
    const char *anchors[] = { workspace_anchor, attachments_anchor };
    const char *guests[] = { "/var/minis/workspace", "/var/minis/attachments" };
    return open_routed(argument, library_root, anchors, guests, 2, maximum_bytes);
}

int minis_dev_open_session_input(const char *argument, const char *library_root,
                                 const char *workspace_anchor, const char *attachments_anchor,
                                 const char *offloads_anchor, const char *browser_anchor,
                                 uint64_t maximum_bytes) {
    const char *anchors[] = { workspace_anchor, attachments_anchor, offloads_anchor, browser_anchor };
    const char *guests[] = { "/var/minis/workspace", "/var/minis/attachments", "/var/minis/offloads", "/var/minis/browser" };
    return open_routed(argument, library_root, anchors, guests, 4, maximum_bytes);
}

// MARK: - Global read-only roots (shared / memory / skills / one entry per mount)
//
// These four guest prefixes are global storage: the app's own shared, memory and
// skills directories plus the folders the user mounted. They are opened by the
// same walk (openat + O_NOFOLLOW per component) as the session buckets, but the
// rules are stricter, because these are read-only by contract:
//   * a component that starts with '.' (".ssh", ".git", ".env") is refused;
//   * the file must be an existing regular file with exactly one link, so
//     directories, FIFOs, devices and hard links never reach a caller;
//   * nothing below the root may be a link, so a mount name is matched against
//     its own app-resolved host directory and never through the fakefs symlink;
//   * a root may not name one of the four per-chat buckets, which keeps this
//     entry point from becoming a second way to read another chat's files;
//   * the file is never copied: only a read-only descriptor is handed out and
//     the caller pages with pread, so a 2 GiB file costs one page of memory.

static int hidden_component(const char *relative) {
    const char *part = relative;
    for (const char *end = relative; ; end++) {
        if (*end != '/' && *end != '\0') continue;
        if (end > part && part[0] == '.') return 1;
        if (*end == '\0') return 0;
        part = end + 1;
    }
}

static int session_bucket_guest(const char *guest) {
    static const char *const buckets[] = { "/var/minis/workspace", "/var/minis/attachments",
                                           "/var/minis/offloads", "/var/minis/browser" };
    for (size_t index = 0; index < sizeof(buckets) / sizeof(buckets[0]); index++) {
        if (strcmp(guest, buckets[index]) == 0 || tail_inside(guest, buckets[index])) return 1;
    }
    return 0;
}

// Trusted host spellings are matched before guest spellings, so a fixture whose
// trusted root happens to live under /var/minis stays unambiguous. Returns 0
// with *anchor/*tail set, or 1 with *unavailable set when only the guest form
// matched a root the app reports as absent.
static int read_only_anchor(const char *argument, const minis_dev_readonly_root *roots,
                            size_t root_count, const char **anchor, const char **tail,
                            int *unavailable) {
    for (size_t index = 0; index < root_count; index++) {
        if (!roots[index].host) continue;
        const char *rest = tail_inside(var_alias(argument), var_alias(roots[index].host));
        if (rest) { *anchor = roots[index].host; *tail = rest; return 0; }
    }
    for (size_t index = 0; index < root_count; index++) {
        const char *rest = tail_inside(var_alias(argument), var_alias(roots[index].guest));
        if (!rest) continue;
        if (!roots[index].host) { *unavailable = 1; return 1; }
        *anchor = roots[index].host; *tail = rest; return 0;
    }
    return 1;
}

int minis_dev_open_readonly_input(const char *argument,
                                  const minis_dev_readonly_root *roots,
                                  size_t root_count, uint64_t maximum_bytes) {
    if (!plain_absolute(argument) || !roots || !root_count) { errno = EINVAL; return -1; }
    for (size_t index = 0; index < root_count; index++) {
        if (!plain_absolute(roots[index].guest)) { errno = EINVAL; return -1; }
        if (roots[index].host && !plain_absolute(roots[index].host)) { errno = EINVAL; return -1; }
        if (!tail_inside(roots[index].guest, "/var/minis") || session_bucket_guest(roots[index].guest)) {
            errno = EINVAL; return -1;
        }
    }
    const char *anchor = NULL, *tail = NULL;
    int unavailable = 0;
    if (read_only_anchor(argument, roots, root_count, &anchor, &tail, &unavailable) != 0) {
        errno = unavailable ? ENOENT : EACCES; return -1;
    }
    // plain_absolute() already refused ".", "..", "//", a trailing slash and a
    // backslash; hidden components and an empty tail are refused here.
    if (!tail || !*tail || hidden_component(tail)) { errno = EACCES; return -1; }
    // Only the app-resolved root is canonicalised. Every component below it is
    // walked with O_NOFOLLOW, including the mount name itself.
    char canonical[DEV_PATH_LIMIT];
    if (!realpath(anchor, canonical)) return -1;
    char expected[DEV_PATH_LIMIT];
    const char *slash = strrchr(tail, '/');
    int written = slash
        ? snprintf(expected, sizeof(expected), "%s/%.*s", canonical, (int)(slash - tail), tail)
        : snprintf(expected, sizeof(expected), "%s", canonical);
    if (written < 0 || written >= (int)sizeof(expected)) { errno = ENAMETOOLONG; return -1; }
    int root = open(canonical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (root < 0) return -1;
    int fd = open_below(root, tail);
    int saved = errno;
    close(root);
    if (fd < 0) { errno = saved; return -1; }
    struct stat metadata;
    if (fstat(fd, &metadata) != 0 || verify_opened(fd, expected) != 0) {
        saved = errno; close(fd); errno = saved; return -1;
    }
    if (!S_ISREG(metadata.st_mode) || metadata.st_nlink != 1 || metadata.st_size < 0) {
        close(fd); errno = EACCES; return -1;
    }
    if ((uint64_t)metadata.st_size > maximum_bytes) { close(fd); errno = EFBIG; return -1; }
    return fd;
}
