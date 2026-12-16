// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>
#import "DevOffload.h"
#import "../NativeOffloads/NativeOffloadUtils.h"
#include "kernel/native_offload.h"
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>

#if __has_include("Minis-Swift.h")
#import "Minis-Swift.h"
#else
@interface MinisDevRequest : NSObject
- (void)expire;
- (NSTimeInterval)waitBoundSeconds;
@end
@interface MinisDevBridge : NSObject
+ (MinisDevRequest *)beginWithOperation:(NSString *)operation json:(NSString *)json
                              inputPath:(NSString * _Nullable)inputPath fsContext:(uint64_t)fsContext
                             completion:(void (^)(NSDictionary *))completion;
@end
#endif

static NSDictionary *dev_error(NSString *operation, NSString *code, NSString *message) {
    return @{ @"ok": @NO, @"tool": @"minis-dev", @"operation": operation ?: @"",
              @"error": @{ @"code": code, @"message": message } };
}

// Input paths are resolved by DevelopmentSessionInput using the issuing
// context's MinisFsRouter anchors, never the legacy fakefs/Documents resolver.

static NSString *const DEV_HELP =
    @"minis-dev — isolated Minis development service (CLI opt-in defaults OFF)\n"
     "  minis-dev schema [operation] [--compact]\n"
     "  minis-dev call <operation> --json '<object>' [--input <guest-file>] [--compact] [-q]\n"
     "schema is available while disabled; call requires the Development Center toggle.\n"
     "Calls require a known issuing chat; context 0/unknown CLI callers are denied.\n"
     "Use schema examples: they are encoded from the actual Apelin request types.\n"
     "--input is read-only, workspace/attachments only, descriptor index 0 for\n"
     "toolchainSetup/sdkImport/transferInspect/transferImport/sourceArchiveImport; never host-root.\n"
     "Ordinary source ZIP: sourceArchiveImport into a NEW workspace, source under Source/.\n"
     "ZIP is not Apelin transfer format; no build recipe or uploaded script is run by import.\n"
     "Use exact conversation attachment path; apelin_native attachmentList lists real metadata.\n"
     "Project sources: projectFileList/projectFileRead/projectFileWrite JSON.\n"
     "SDK inspection: sdkAnalyzeFramework/sdkReadHeader use registered SDKs.\n"
     "Engine bridging adds no confirmation; native validation remains active.\n"
     "No --yes or caller-supplied approval digest.\n"
     "Task handles mean submitted, NOT completed; follow the appropriate attach.\n"
     "A lost reply after submission is outcome_unknown. Never blindly retry.\n"
     "Exit: 0 success; 2 invalid request; 124 safe pre-submit timeout;\n"
     "125 rejected; 126 disabled; 75 outcome unknown; 1 service/native error.\n";

static int dev_exit(NSDictionary *envelope) {
    if ([envelope[@"ok"] boolValue]) return 0;
    NSString *code = [envelope[@"error"] isKindOfClass:NSDictionary.class] ? envelope[@"error"][@"code"] : nil;
    if ([code isEqualToString:@"permission_denied"]) return 126;
    if ([code isEqualToString:@"timeout"] || [code isEqualToString:@"confirmation_timeout"]) return 124;
    if ([code isEqualToString:@"user_rejected"]) return 125;
    if ([code isEqualToString:@"outcome_unknown"]) return 75;
    if ([code isEqualToString:@"bad_request"] || [code isEqualToString:@"unknown_operation"]) return 2;
    return 1;
}

static int dev_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd) {
    @autoreleasepool {
        // MUST read current->group->fs_context on this original guest thread,
        // before ANY dispatch/Task hop. The bridge must not infer active chat.
        const uint64_t fsContext = noff_current_fs_context();
        (void)stdin_fd;
        if (argc < 2 || noff_has_flag(argc, argv, "--help") || noff_has_flag(argc, argv, "-h")) {
            noff_emit_help(stderr_fd, DEV_HELP); return 0;
        }
        NSString *mode = [NSString stringWithUTF8String:argv[1]];
        NSString *operation = nil, *json = nil, *inputPath = nil;
        BOOL compact = NO, quiet = NO;
        NSDictionary *error = nil;
        int index = 2;
        if ([mode isEqualToString:@"call"]) {
            if (index < argc && argv[index][0] != '-') operation = [NSString stringWithUTF8String:argv[index++]];
        } else if ([mode isEqualToString:@"schema"]) {
            operation = @"schema";
            NSString *filter = nil;
            if (index < argc && argv[index][0] != '-') filter = [NSString stringWithUTF8String:argv[index++]];
            NSData *data = [NSJSONSerialization dataWithJSONObject:filter ? @{@"operation": filter} : @{} options:0 error:nil];
            json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        } else error = dev_error(mode, @"bad_request", @"Expected schema or call; use minis-dev --help");
        for (; index < argc && !error; index++) {
            NSString *flag = [NSString stringWithUTF8String:argv[index]];
            if ([flag isEqualToString:@"--compact"]) compact = YES;
            else if ([flag isEqualToString:@"-q"] || [flag isEqualToString:@"--quiet"]) quiet = YES;
            else if (([flag isEqualToString:@"--json"] || [flag isEqualToString:@"--input"]) && [mode isEqualToString:@"call"] && index + 1 < argc) {
                NSString *value = [NSString stringWithUTF8String:argv[++index]];
                if ([flag isEqualToString:@"--json"] && !json) json = value;
                else if ([flag isEqualToString:@"--input"] && !inputPath) inputPath = value;
                else error = dev_error(operation, @"bad_request", @"Duplicate --json or --input");
            } else error = dev_error(operation, @"bad_request", [NSString stringWithFormat:@"Unknown, duplicate or incomplete flag: %@. --yes is never supported.", flag]);
        }
        if (!error && (!operation.length || !json)) error = dev_error(operation, @"bad_request", @"call requires an operation and --json object");
        if (!error && [NSThread isMainThread]) error = dev_error(operation, @"wrong_thread", @"Native offloads must run on a guest worker thread; no main-thread waiting is allowed");
        if (!error && [json lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 2 * 1024 * 1024) error = dev_error(operation, @"bad_request", @"JSON request exceeds 2 MiB");
        if (!error && inputPath && ![@[@"toolchainSetup", @"sdkImport", @"transferImport", @"transferInspect", @"sourceArchiveImport"] containsObject:operation]) {
            error = dev_error(operation, @"bad_request", @"--input is restricted to toolchain/SDK/transfer/source ZIP descriptor imports");
        }
        if (error) {
            noff_emit_json(stdout_fd, error, compact, NO); return dev_exit(error);
        }
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        NSLock *resultLock = [NSLock new];
        __block NSDictionary *result = nil;
        MinisDevRequest *ticket = [MinisDevBridge beginWithOperation:operation json:json inputPath:inputPath fsContext:fsContext completion:^(NSDictionary *reply) {
            [resultLock lock]; result = reply; [resultLock unlock];
            dispatch_semaphore_signal(done);
        }];
        // Swift has its own 110-second expiry. If the executor is starved,
        // invalidate its ticket BEFORE returning. No queued main-thread work
        // can later enqueue an install/build/write under that ticket.
        long waiting = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)([ticket waitBoundSeconds] * NSEC_PER_SEC)));
        // Recovery owns bounded child requests; do not return its intermediate
        // disconnection as a final CLI result. User stop cancels Swift's task
        // and signals this semaphore through the single final callback.
        while (waiting != 0 && [ticket isRecovering]) {
            waiting = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
        }
        if (waiting != 0) [ticket expire];
        [resultLock lock]; NSDictionary *reply = result; [resultLock unlock];
        if (!reply) reply = dev_error(operation, @"outcome_unknown", @"Callback did not arrive within the native wait bound. Ticket invalidated; do not retry mutations before reconciling service state.");
        noff_emit_json(stdout_fd, reply, compact, quiet && [reply[@"ok"] boolValue]);
        return dev_exit(reply);
    }
}

void minis_dev_offload_register(void) {
    int result = native_offload_add_handler("minis-dev", dev_handler);
    if (result == 0) noff_ensure_guest_stub("/usr/local/bin/minis-dev");
    else NSLog(@"DevelopmentKit: minis-dev registration failed (%d)", result);
}

void dev_offload_register(void) { minis_dev_offload_register(); }
