#import "KiwixBridge.h"

#include <map>
#include <memory>
#include <mutex>
#include <string>

#include <kiwix/library.h>
#include <kiwix/manager.h>
#include <kiwix/name_mapper.h>
#include <kiwix/server.h>

static NSString *const KiwixErrorDomain = @"org.projectoutpost.kiwix";

/// The file-system form of a path, or false when it has none (an embedded
/// NUL, say): -fileSystemRepresentation would raise.
static bool FileName(NSString *path, std::string &out) {
    char buffer[PATH_MAX];
    if (![path getFileSystemRepresentation:buffer maxLength:sizeof buffer]) return false;
    out = buffer;
    return true;
}

static NSError *KiwixError(NSString *message) {
    return [NSError errorWithDomain:KiwixErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation KiwixBridge {
    std::mutex _lock;
    std::shared_ptr<kiwix::Library> _library;
    std::shared_ptr<kiwix::UpdatableNameMapper> _names;
    std::unique_ptr<kiwix::Server> _server;
    std::map<std::string, std::string> _idByPath; // archive path -> book id
}

- (instancetype)init {
    if ((self = [super init])) {
        _library = kiwix::Library::create();
        // With date-less aliases, as the node runs kiwix-serve (--nodatealiases
        // adds them, despite its name): the Library page links to them.
        _names = std::make_shared<kiwix::UpdatableNameMapper>(_library, true);
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (NSArray<NSString *> *)setBooks:(NSArray<NSString *> *)paths {
    std::lock_guard<std::mutex> guard(_lock);
    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    std::map<std::string, bool> wanted;
    for (NSString *path in paths) {
        std::string p;
        if (FileName(path, p)) wanted[p] = true;
    }
    // Take away the archives no longer listed.
    for (auto it = _idByPath.begin(); it != _idByPath.end();) {
        if (wanted.count(it->first) == 0) {
            try { _library->removeBookById(it->second); } catch (...) {}
            it = _idByPath.erase(it);
        } else {
            ++it;
        }
    }
    // Add the new ones; a file that is not a readable archive is skipped.
    kiwix::Manager manager(_library);
    for (NSString *path in paths) {
        std::string p;
        if (!FileName(path, p)) {
            [failed addObject:path.lastPathComponent];
            continue;
        }
        if (_idByPath.count(p)) continue;
        std::string id;
        try {
            id = manager.addBookFromPathAndGetId(p);
        } catch (...) {
            id.clear();
        }
        if (id.empty()) {
            [failed addObject:path.lastPathComponent];
        } else {
            _idByPath[p] = id;
        }
    }
    try { _names->update(); } catch (...) {}
    return failed;
}

- (NSInteger)bookCount {
    std::lock_guard<std::mutex> guard(_lock);
    return (NSInteger)_idByPath.size();
}

- (BOOL)startOnPort:(NSInteger)port error:(NSError **)error {
    return [self startOnPort:port root:@"" error:error];
}

- (BOOL)startOnPort:(NSInteger)port root:(NSString *)root error:(NSError **)error {
    std::lock_guard<std::mutex> guard(_lock);
    [self stopLocked];
    try {
        auto server = std::make_unique<kiwix::Server>(_library, _names);
        // The settings the node gives kiwix-serve.
        server->setAddress("127.0.0.1");
        if (root.length > 0) server->setRoot(std::string(root.UTF8String));
        server->setPort((int)port);
        server->setNbThreads(4);
        server->setMultiZimSearchLimit(50);
        server->setBlockExternalLinks(true);
        if (!server->start()) {
            if (error) *error = KiwixError([NSString stringWithFormat:@"The library could not listen on port %ld.", (long)port]);
            return NO;
        }
        _server = std::move(server);
        return YES;
    } catch (const std::exception &e) {
        if (error) *error = KiwixError([NSString stringWithFormat:@"The library could not start: %s", e.what()]);
    } catch (...) {
        if (error) *error = KiwixError(@"The library could not start.");
    }
    return NO;
}

- (void)stop {
    std::lock_guard<std::mutex> guard(_lock);
    [self stopLocked];
}

- (void)stopLocked {
    if (_server) {
        try { _server->stop(); } catch (...) {}
        _server.reset();
    }
}

@end
