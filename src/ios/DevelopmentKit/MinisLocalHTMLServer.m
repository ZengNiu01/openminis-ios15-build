// Read-only, loopback-only transport for manual local HTML previews.
#import "MinisLocalHTMLServer.h"
#import <arpa/inet.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <poll.h>
#import <time.h>
#import <stdlib.h>

static const off_t MLMaxFileBytes = 16 * 1024 * 1024;
static const NSUInteger MLMaxHeaderBytes = 8192;

// Total deadlines, not renewable idle timeouts. Nonblocking sockets + poll make
// partial requests, EINTR and backpressure consume the same finite budget.
static double MLClock(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}
static BOOL MLWait(int fd, short events, double deadline) {
    for (;;) {
        double remaining = deadline - MLClock();
        if (remaining <= 0) return NO;
        struct pollfd p = {fd, events, 0};
        int n = poll(&p, 1, (int)MIN(remaining * 1000.0 + 1.0, 10000.0));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        if (p.revents & events) return YES;
        return NO;
    }
}
static ssize_t MLReceive(int fd, void *bytes, size_t length, double deadline) {
    while (MLWait(fd, POLLIN, deadline)) {
        ssize_t n = recv(fd, bytes, length, 0);
        if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        return n;
    }
    return -1;
}
static BOOL MLSend(int fd, const void *bytes, size_t length, double deadline) {
    const char *p = bytes;
    while (length && MLWait(fd, POLLOUT, deadline)) {
        ssize_t n = send(fd, p, length, 0);
        if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        if (n <= 0) return NO;
        p += n; length -= (size_t)n;
    }
    return length == 0;
}

static BOOL MLReply(int fd, NSInteger code, NSString *mime, off_t length, double deadline) {
    NSString *reason = @{@200:@"OK", @400:@"Bad Request", @403:@"Forbidden",
                         @404:@"Not Found", @405:@"Method Not Allowed",
                         @413:@"Content Too Large", @431:@"Request Header Fields Too Large"}[@(code)] ?: @"Error";
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 %ld %@\r\nContent-Type: %@\r\nContent-Length: %lld\r\n"
         "Connection: close\r\nCache-Control: no-store\r\n"
         "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n"
         "Cross-Origin-Resource-Policy: same-origin\r\n"
         "Content-Security-Policy: frame-ancestors 'none'\r\n%@\r\n",
        (long)code, reason, mime, (long long)length,
        code == 405 ? @"Allow: GET, HEAD\r\n" : @""];
    NSData *data = [head dataUsingEncoding:NSUTF8StringEncoding];
    return MLSend(fd, data.bytes, data.length, deadline);
}

static NSString *MLMime(NSString *name) {
    static NSDictionary *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        types = @{@"html":@"text/html; charset=utf-8", @"htm":@"text/html; charset=utf-8",
                  @"css":@"text/css; charset=utf-8", @"js":@"application/javascript",
                  @"mjs":@"application/javascript", @"json":@"application/json",
                  @"txt":@"text/plain; charset=utf-8", @"csv":@"text/csv; charset=utf-8",
                  @"md":@"text/markdown; charset=utf-8", @"svg":@"image/svg+xml",
                  @"png":@"image/png", @"jpg":@"image/jpeg", @"jpeg":@"image/jpeg",
                  @"gif":@"image/gif", @"webp":@"image/webp", @"avif":@"image/avif",
                  @"ico":@"image/x-icon", @"woff":@"font/woff", @"woff2":@"font/woff2",
                  @"ttf":@"font/ttf", @"otf":@"font/otf", @"wasm":@"application/wasm",
                  @"pdf":@"application/pdf"};
    });
    return types[name.pathExtension.lowercaseString];
}

// Decode exactly once; walk each component relative to a pinned directory FD.
// No directory listing, dotfiles, symlinks, hardlinks or special files.
static int MLOpenFile(int root, NSString *encoded, NSString **mime, off_t *size) {
    NSString *name = encoded.stringByRemovingPercentEncoding;
    if (!name.length || [name hasPrefix:@"/"] || [name containsString:@"\\"] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        return -1;
    NSArray<NSString *> *parts = [name componentsSeparatedByString:@"/"];
    for (NSString *part in parts) {
        if (!part.length || [part hasPrefix:@"."]) return -1;
    }
    NSString *type = MLMime(parts.lastObject);
    if (!type) return -1;
    int current = fcntl(root, F_DUPFD_CLOEXEC, 0);
    if (current < 0) return -1;
    for (NSUInteger i = 0; i < parts.count; i++) {
        BOOL last = i + 1 == parts.count;
        int flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK;
        if (!last) flags |= O_DIRECTORY;
        int next = openat(current, parts[i].fileSystemRepresentation, flags);
        close(current);
        if (next < 0) return -1;
        current = next;
    }
    struct stat st;
    if (fstat(current, &st) || !S_ISREG(st.st_mode) || st.st_nlink != 1 ||
        st.st_size < 0 || st.st_size > MLMaxFileBytes) {
        close(current); return -1;
    }
    *mime = type; *size = st.st_size;
    return current;
}

// The caller displays and approves this exact resolved directory before start.
// Opening every ancestor with NOFOLLOW rejects both pre-existing symlinks and
// substitutions during the walk, rather than relying on a realpath TOCTOU check.
static int MLPinnedDirectory(NSURL *directory) {
    NSArray<NSString *> *parts = directory.path.pathComponents;
    if (!directory.isFileURL || parts.count < 2 || ![parts[0] isEqualToString:@"/"] ||
        [directory.path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        return -1;
    int current = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (current < 0) return -1;
    for (NSUInteger i = 1; i < parts.count; i++) {
        NSString *part = parts[i];
        if (!part.length || [part isEqualToString:@"."] || [part isEqualToString:@".."]) {
            close(current); return -1;
        }
        int next = openat(current, part.fileSystemRepresentation,
                          O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
        close(current);
        if (next < 0) return -1;
        current = next;
    }
    return current;
}

@interface MinisLocalHTMLServer ()
@property (nonatomic, readwrite, nullable) NSURL *previewURL;
@property (nonatomic, readwrite, nullable) NSString *failureMessage;
@end

@implementation MinisLocalHTMLServer {
    NSLock *_lock;
    NSMutableSet<NSNumber *> *_clients;
    dispatch_source_t _listener;
    dispatch_queue_t _queue;
    int _root;
    BOOL _used;
    BOOL _stopped;
    NSString *_prefix;
    NSString *_authority;
}

- (instancetype)init {
    if ((self = [super init])) {
        _root = -1;
        _lock = [NSLock new];
        _clients = [NSMutableSet new];
        _queue = dispatch_queue_create("com.zengniu.minis.html-loopback", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)fail:(NSString *)message {
    self.failureMessage = message;
    [self stop];
    return NO;
}

+ (NSURL *)canonicalFileURLForPreview:(NSURL *)fileURL {
    if (!fileURL.isFileURL ||
        [fileURL.path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        return nil;
    const char *input = fileURL.fileSystemRepresentation;
    char *physical = input ? realpath(input, NULL) : NULL;
    if (!physical) return nil;
    NSURL *canonical = [NSURL fileURLWithFileSystemRepresentation:physical isDirectory:NO relativeToURL:nil];
    free(physical);
    return canonical;
}

- (BOOL)startWithFileURL:(NSURL *)fileURL approvedDirectoryURL:(NSURL *)directoryURL {
    if (_used || _stopped) return NO;
    _used = YES;
    if (!fileURL.isFileURL || ![@[@"html", @"htm"] containsObject:fileURL.pathExtension.lowercaseString])
        return [self fail:@"请选择本地 HTML 文件。"];
    if (![fileURL.URLByDeletingLastPathComponent.path isEqualToString:directoryURL.path])
        return [self fail:@"预览目录与已确认的目录不一致。请关闭后重新选择。"];
    _root = MLPinnedDirectory(directoryURL);
    if (_root < 0) return [self fail:@"无法只读访问 HTML 所在目录。"];
    NSString *name = fileURL.lastPathComponent;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSString *encoded = [name stringByAddingPercentEncodingWithAllowedCharacters:allowed];
    NSString *mime; off_t size;
    int check = encoded ? MLOpenFile(_root, encoded, &mime, &size) : -1;
    if (check < 0) return [self fail:@"HTML 文件不可读、不是普通文件，或超过 16 MiB。"];
    close(check);
    int sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) return [self fail:@"无法创建本地预览服务。"];
    struct sockaddr_in addr = {0};
    addr.sin_len = sizeof(addr); addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK); addr.sin_port = 0;
    socklen_t length = sizeof(addr);
    if (bind(sock, (struct sockaddr *)&addr, sizeof(addr)) || listen(sock, 8) ||
        getsockname(sock, (struct sockaddr *)&addr, &length) ||
        fcntl(sock, F_SETFL, O_NONBLOCK) < 0 || fcntl(sock, F_SETFD, FD_CLOEXEC) < 0) {
        close(sock); return [self fail:@"本地预览服务启动失败。"];
    }
    _prefix = [NSString stringWithFormat:@"/%@/", NSUUID.UUID.UUIDString.lowercaseString];
    _authority = [NSString stringWithFormat:@"127.0.0.1:%u", ntohs(addr.sin_port)];
    self.previewURL = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@%@%@", _authority, _prefix, encoded]];
    _listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)sock, 0, _queue);
    if (!_listener) { close(sock); return [self fail:@"本地预览监听不可用。"]; }
    __weak MinisLocalHTMLServer *weakSelf = self;
    dispatch_source_set_event_handler(_listener, ^{ [weakSelf acceptFrom:sock]; });
    dispatch_source_set_cancel_handler(_listener, ^{ close(sock); });
    dispatch_resume(_listener);
    // A dismissed/lost preview cannot leave a permanent local listener behind.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * 60 * NSEC_PER_SEC), _queue, ^{ [weakSelf stop]; });
    return YES;
}

- (void)acceptFrom:(int)listener {
    for (NSUInteger i = 0; i < 16; i++) {
        int client = accept(listener, NULL, NULL);
        if (client < 0) { if (errno == EINTR) continue; return; }
        int flags = fcntl(client, F_GETFL);
        int yes = 1;
        if (flags < 0 || fcntl(client, F_SETFD, FD_CLOEXEC) < 0 ||
            fcntl(client, F_SETFL, flags | O_NONBLOCK) < 0 ||
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes))) {
            close(client); continue;
        }
        double acceptedAt = MLClock();
        [_lock lock];
        int root = (!_stopped && _clients.count < 8) ? fcntl(_root, F_DUPFD_CLOEXEC, 0) : -1;
        if (root >= 0) [_clients addObject:@(client)];
        [_lock unlock];
        if (root < 0) { close(client); continue; }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @autoreleasepool { [self serve:client root:root acceptedAt:acceptedAt]; }
            close(root);
            [self->_lock lock];
            [self->_clients removeObject:@(client)];
            close(client);
            [self->_lock unlock];
        });
    }
}

- (void)serve:(int)client root:(int)root acceptedAt:(double)acceptedAt {
    const double headerDeadline = acceptedAt + 3.0;
    const double deadline = acceptedAt + 13.0;
    NSMutableData *bytes = [NSMutableData data];
    NSData *terminator = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange boundary = NSMakeRange(NSNotFound, 0);
    while (bytes.length < MLMaxHeaderBytes) {
        char chunk[1024];
        ssize_t n = MLReceive(client, chunk, MIN(sizeof(chunk), MLMaxHeaderBytes - bytes.length), headerDeadline);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return;
        [bytes appendBytes:chunk length:(NSUInteger)n];
        boundary = [bytes rangeOfData:terminator options:0 range:NSMakeRange(0, bytes.length)];
        if (boundary.location != NSNotFound) break;
    }
    if (boundary.location == NSNotFound) { MLReply(client, 431, @"text/plain", 0, deadline); return; }
    NSString *header = [[NSString alloc] initWithData:[bytes subdataWithRange:NSMakeRange(0, boundary.location)]
                                            encoding:NSISOLatin1StringEncoding];
    NSArray<NSString *> *lines = [header componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *request = [lines.firstObject componentsSeparatedByString:@" "];
    if (request.count != 3 || ![request[2] isEqualToString:@"HTTP/1.1"]) {
        MLReply(client, 400, @"text/plain", 0, deadline); return;
    }
    NSString *method = request[0];
    if (![@[@"GET", @"HEAD"] containsObject:method]) { MLReply(client, 405, @"text/plain", 0, deadline); return; }
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary new];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound || colon.location == 0 || [line hasPrefix:@" "] || [line hasPrefix:@"\t"]) {
            MLReply(client, 400, @"text/plain", 0, deadline); return;
        }
        NSString *key = [[line substringToIndex:colon.location] lowercaseString];
        if (headers[key]) { MLReply(client, 400, @"text/plain", 0, deadline); return; }
        headers[key] = [[line substringFromIndex:colon.location + 1]
                        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    NSString *origin = [@"http://" stringByAppendingString:_authority];
    if (![headers[@"host"] isEqualToString:_authority] ||
        (headers[@"origin"] && ![headers[@"origin"] isEqualToString:origin]) ||
        [headers[@"sec-fetch-site"] isEqualToString:@"cross-site"]) {
        MLReply(client, 403, @"text/plain", 0, deadline); return;
    }
    if (headers[@"transfer-encoding"] ||
        (headers[@"content-length"] && ![headers[@"content-length"] isEqualToString:@"0"])) {
        MLReply(client, 400, @"text/plain", 0, deadline); return;
    }
    NSString *path = [[request[1] componentsSeparatedByString:@"?"] firstObject];
    if (![path hasPrefix:_prefix]) { MLReply(client, 404, @"text/plain", 0, deadline); return; }
    NSString *mime; off_t size;
    int file = MLOpenFile(root, [path substringFromIndex:_prefix.length], &mime, &size);
    if (file < 0) { MLReply(client, 404, @"text/plain", 0, deadline); return; }
    if (!MLReply(client, 200, mime, size, deadline)) { close(file); return; }
    if ([method isEqualToString:@"GET"]) {
        char chunk[32768];
        off_t remaining = size;
        while (remaining > 0 && MLClock() < deadline) {
            ssize_t n = read(file, chunk, (size_t)MIN((off_t)sizeof(chunk), remaining));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0 || !MLSend(client, chunk, (size_t)n, deadline)) break;
            remaining -= n;
        }
    }
    close(file);
}

- (void)stop {
    [_lock lock];
    if (!_stopped) {
        _stopped = YES;
        if (_listener) { dispatch_source_cancel(_listener); _listener = nil; }
        if (_root >= 0) { close(_root); _root = -1; }
        // Workers own close(); shutdown only, preventing FD-reuse double closes.
        for (NSNumber *client in _clients) shutdown(client.intValue, SHUT_RDWR);
    }
    [_lock unlock];
}

- (void)dealloc { [self stop]; }
@end
