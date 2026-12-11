#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The library engine inside the app: libkiwix's own web server, the one
/// kiwix-serve is built from, serving the installed archives on a loopback
/// port. Safe to call from any thread.
@interface KiwixBridge : NSObject

/// Makes exactly these ZIM files the library, and returns the base names of
/// those that would not open. A running server sees the change at once.
- (NSArray<NSString *> *)setBooks:(NSArray<NSString *> *)paths;

/// How many archives the library holds.
@property (nonatomic, readonly) NSInteger bookCount;

/// Serves the library on 127.0.0.1:port, replacing a server already running.
- (BOOL)startOnPort:(NSInteger)port error:(NSError **)error;

/// The same, with everything under `root` (a secret path, so other apps on
/// the device that find the port get nothing).
- (BOOL)startOnPort:(NSInteger)port root:(NSString *)root error:(NSError **)error;

/// Stops the server, if one runs.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
