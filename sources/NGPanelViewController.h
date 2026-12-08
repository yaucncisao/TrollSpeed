// NGPanelViewController.h —— ESP 开关面板（替换 TrollSpeed 的网速显示）

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 面板外观模式
typedef NS_ENUM(NSInteger, NGPanelMode) {
    NGPanelModeBall  = 0,   // 收起：只显示悬浮球
    NGPanelModePanel = 1,   // 展开：完整开关列表
};

@interface NGPanelViewController : UIViewController

/// 当前模式（读写都会触发 UI 更新）
@property (nonatomic, assign) NGPanelMode mode;

/// passthrough —— 给 HUDMainWindow._ignoresHitTest 用
+ (BOOL)passthroughMode;

@end

NS_ASSUME_NONNULL_END
