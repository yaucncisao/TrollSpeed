// NGConfig.mm —— 读写游戏沙盒 ng_config.json 实现

#import "NGConfig.h"
#include <sys/stat.h>
#include <unistd.h>
#include <dirent.h>

#define NG_GAME_BUNDLE   @"com.netease.party"
#define NG_CONTAINER_DIR @"/var/mobile/Containers/Data/Application"
#define NG_CFG_NAME      @"ng_config.json"
#define NG_MOBILE_UID    501
#define NG_MOBILE_GID    501

// 缓存：避免每次都扫目录
static NSString *gCachedDoc = nil;
static NSString *gCachedUUID = nil;

static NSString *NGLogPath(void) {
    return @"/var/mobile/Library/Caches/ch.xxtou.nghud.log";
}

static void NGLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"[NGConfig] %@\n", msg];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:NGLogPath()];
    if (!fh) {
        [[NSFileManager defaultManager] createFileAtPath:NGLogPath()
                                                contents:nil
                                              attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:NGLogPath()];
    }
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
}

/// 判断某个容器目录是不是蛋仔的
static BOOL NGIsGameContainer(NSString *containerPath) {
    // 判据 1：Library/Preferences/<bundleid>.plist 存在（最可靠）
    NSString *pref = [containerPath stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"Library/Preferences/%@.plist", NG_GAME_BUNDLE]];
    if ([[NSFileManager defaultManager] fileExistsAtPath:pref]) return YES;

    // 判据 2：Documents 下有我们的 ng_boot.py 或 ng_marker.txt
    NSString *docs = [containerPath stringByAppendingPathComponent:@"Documents"];
    for (NSString *f in @[@"ng_boot.py", @"ng_marker.txt", @"ng_boot.log"]) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:
             [docs stringByAppendingPathComponent:f]]) return YES;
    }
    return NO;
}

NSString * _Nullable NGFindGameDocuments(void) {
    // 缓存命中且仍然有效
    if (gCachedDoc) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:gCachedDoc]) {
            return gCachedDoc;
        }
        NGLog(@"缓存失效（沙盒可能已重建）：%@", gCachedDoc);
        gCachedDoc = nil;
        gCachedUUID = nil;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *err = nil;
    NSArray *items = [fm contentsOfDirectoryAtPath:NG_CONTAINER_DIR error:&err];
    if (!items) {
        NGLog(@"列 %@ 失败：%@", NG_CONTAINER_DIR, err.localizedDescription);
        return nil;
    }

    for (NSString *uuid in items) {
        NSString *container = [NG_CONTAINER_DIR stringByAppendingPathComponent:uuid];
        if (NGIsGameContainer(container)) {
            NSString *docs = [container stringByAppendingPathComponent:@"Documents"];
            gCachedDoc = docs;
            gCachedUUID = uuid;
            NGLog(@"找到游戏沙盒：%@", docs);
            return docs;
        }
    }
    NGLog(@"未找到游戏沙盒（游戏可能未安装或未运行过）");
    return nil;
}

BOOL NGGameSandboxChanged(void) {
    NSString *doc = NGFindGameDocuments();
    if (!doc) return YES;
    if (!gCachedUUID) return YES;
    NSString *cur = [[doc stringByDeletingLastPathComponent] lastPathComponent];
    return ![cur isEqualToString:gCachedUUID];
}

NSMutableDictionary *NGReadConfig(void) {
    NSString *doc = NGFindGameDocuments();
    if (!doc) return [NSMutableDictionary dictionary];

    NSString *path = [doc stringByAppendingPathComponent:NG_CFG_NAME];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) {
        NGLog(@"读不到 %@（首次运行？）", path);
        return [NSMutableDictionary dictionary];
    }

    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        NGLog(@"解析失败（可能游戏正在写）：%@", err.localizedDescription);
        return [NSMutableDictionary dictionary];
    }
    return [obj mutableCopy];
}

BOOL NGWriteConfig(NSDictionary *cfg) {
    NSString *doc = NGFindGameDocuments();
    if (!doc) { NGLog(@"写入失败：找不到沙盒"); return NO; }

    NSString *path = [doc stringByAppendingPathComponent:NG_CFG_NAME];

    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:cfg
                                                  options:0
                                                    error:&err];
    if (!data) { NGLog(@"序列化失败：%@", err.localizedDescription); return NO; }

    // 关键：用 NSDataWritingAtomic 会走「新建临时文件 + rename」，
    // 那会让属主变成 root。这里改用直接覆盖（truncate），保持 mobile 属主。
    // 已实测：root 用 > 覆盖已有文件，属主不变。
    int fd = open([path fileSystemRepresentation], O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        NGLog(@"open 失败：%s", strerror(errno));
        return NO;
    }
    ssize_t w = write(fd, data.bytes, data.length);
    close(fd);
    if (w != (ssize_t)data.length) {
        NGLog(@"write 不完整：%zd/%lu", w, (unsigned long)data.length);
        return NO;
    }

    // 保险：确保属主是 mobile（游戏自己也要能改这个文件）
    if (chown([path fileSystemRepresentation], NG_MOBILE_UID, NG_MOBILE_GID) != 0) {
        NGLog(@"chown 失败：%s（非致命）", strerror(errno));
    }

    NGLog(@"写入成功 %lu 字节", (unsigned long)data.length);
    return YES;
}

NSInteger NGGetInt(NSString *key, NSInteger defaultValue) {
    NSMutableDictionary *cfg = NGReadConfig();
    id v = cfg[key];
    if (!v) return defaultValue;
    if ([v isKindOfClass:[NSNumber class]]) return [v integerValue];
    return defaultValue;
}

BOOL NGSetInt(NSString *key, NSInteger value) {
    NSMutableDictionary *cfg = NGReadConfig();
    cfg[key] = @(value);
    BOOL ok = NGWriteConfig(cfg);
    NGLog(@"set %@ = %ld -> %@", key, (long)value, ok ? @"OK" : @"FAIL");
    return ok;
}
