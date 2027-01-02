// Manual local HTML preview, not an automation browser or a filesystem API.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface MinisLocalHTMLServer : NSObject
@property (nonatomic, readonly, nullable) NSURL *previewURL;
@property (nonatomic, readonly, nullable) NSString *failureMessage;
// Foundation may shorten /private/var back to the /var symlink. Preserve the
// kernel physical spelling for approval and the subsequent NOFOLLOW walk.
+ (nullable NSURL *)canonicalFileURLForPreview:(NSURL *)fileURL
    NS_SWIFT_NAME(canonicalFileURL(for:));
// Single-use, main-thread start. The caller must first obtain explicit user
// approval for this canonical parent directory. Each ancestor is pinned without
// following symlinks; all HTTP resources remain beneath the resulting FD.
- (BOOL)startWithFileURL:(NSURL *)fileURL
    approvedDirectoryURL:(NSURL *)directoryURL NS_SWIFT_NAME(start(fileURL:approvedDirectoryURL:));
- (void)stop;
@end
NS_ASSUME_NONNULL_END
