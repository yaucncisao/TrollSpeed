// NGConfig.h —— 读写游戏沙盒 ng_config.json
//
// TrollSpeed HUD 运行在独立进程（root + no-sandbox），
// 已实测验证可直接读写游戏沙盒 Documents（见 2026-12-09 第一步验证）。
//
// 关键实测结论：
//   - root 用 truncate(>) 覆盖已有文件时，属主保持 mobile:mobile 不变
//   - 但为绝对安全，写完仍显式 chown 回 501:501
//   - 沙盒 UUID 重打包后会变 → 用动态查找，不硬编码

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 定位游戏沙盒 Documents 目录
/// 返回 nil 表示找不到（游戏未安装）
NSString * _Nullable NGFindGameDocuments(void);

/// 读取整个配置（返回可变的 dict；文件不存在时返回空 dict）
NSMutableDictionary *NGReadConfig(void);

/// 写入整个配置（原子写 + chown 回 mobile）
BOOL NGWriteConfig(NSDictionary *cfg);

/// 读单个键（不存在返回 defaultValue）
NSInteger NGGetInt(NSString *key, NSInteger defaultValue);

/// 写单个键
BOOL NGSetInt(NSString *key, NSInteger value);

/// 沙盒 UUID 是否已变化（用于提示重新定位）
BOOL NGGameSandboxChanged(void);

NS_ASSUME_NONNULL_END
