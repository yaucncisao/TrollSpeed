// NGPanelViewController.mm —— ESP 开关面板实现
//
// 设计：
//   - 收起态：64pt 圆形悬浮球，显示总开关状态（绿=开 / 灰=关）
//   - 展开态：毛玻璃圆角面板，分组 UITableView，每行一个 UISwitch
//   - 点击悬浮球切换；点击面板外区域收起（passthrough）
//
// 配置项与 ng_boot.py 读取的 ng_config.json 完全一致，改这里 ESP 下一帧生效。

#import "NGPanelViewController.h"
#import "NGConfig.h"
#include <notify.h>

// ---------------------------------------------------------------- 配置定义
//
// 重要：这里只放 ng_boot.py 真正会读的键。
// 实测 ng_boot.py 只读 4 类：
//   master  总开关（优先级最高）
//   dist    距离数字显示
//   snap    骨骼点显示
//   human / ai / npc  按 classify() 的角色分类
//
// ally / float / cat_* / night_* / raid_* / ghost_* 是 ng_config.json 里的
// 预留键，ng_boot.py 尚未接线（HANDOVER「未接线的预留开关」），
// 面板上放出来点了也不会生效，故不列入。

typedef struct {
    const char *key;      // ng_config.json 的键
    const char *title;    // 显示名
} NGItem;

typedef struct {
    const char *groupTitle;
    const NGItem *items;
    int count;
} NGGroup;

static const NGItem kGeneralItems[] = {
    {"master", "ESP 总开关"},
};
static const NGItem kTargetItems[] = {
    {"human", "玩家"},
    {"ai",    "AI 托管"},
    {"npc",   "NPC"},
};
static const NGItem kDisplayItems[] = {
    {"dist", "距离数字"},
    {"snap", "骨骼点"},
};

static const NGGroup kGroups[] = {
    {"通用",   kGeneralItems, (int)(sizeof(kGeneralItems)/sizeof(NGItem))},
    {"目标类型", kTargetItems,  (int)(sizeof(kTargetItems)/sizeof(NGItem))},
    {"显示",   kDisplayItems, (int)(sizeof(kDisplayItems)/sizeof(NGItem))},
};
static const int kGroupCount = (int)(sizeof(kGroups)/sizeof(NGGroup));

// ---------------------------------------------------------------- 常量

static const CGFloat kBallSize      = 64.0;
static const CGFloat kPanelWidth    = 320.0;
static const CGFloat kPanelMaxH     = 520.0;
static const CGFloat kRowHeight     = 52.0;
static const CGFloat kHeaderHeight  = 40.0;
static const CGFloat kCornerRadius  = 20.0;
static const CGFloat kTitleHeight   = 60.0;

// 颜色
#define NG_ACCENT   [UIColor colorWithRed:0.20 green:0.85 blue:0.55 alpha:1.0]
#define NG_DIM      [UIColor colorWithWhite:0.55 alpha:1.0]
#define NG_BG       [UIColor colorWithWhite:0.10 alpha:0.92]
#define NG_CARD     [UIColor colorWithWhite:0.16 alpha:1.0]
#define NG_SEP      [UIColor colorWithWhite:1.0 alpha:0.08]

static NGPanelMode gMode = NGPanelModeBall;

// ---------------------------------------------------------------- 单元格

@interface NGRowCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UISwitch *sw;
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) void (^onToggle)(NSString *key, BOOL on);
@end

@implementation NGRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];

        _sw = [[UISwitch alloc] init];
        _sw.onTintColor = NG_ACCENT;
        _sw.translatesAutoresizingMaskIntoConstraints = NO;
        [_sw addTarget:self action:@selector(swChanged:)
       forControlEvents:UIControlEventValueChanged];
        [self.contentView addSubview:_sw];

        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:18],
            [_titleLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_sw.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-18],
            [_sw.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        ]];
    }
    return self;
}

- (void)swChanged:(UISwitch *)s {
    if (self.onToggle) self.onToggle(self.key, s.isOn);
}

@end

// ---------------------------------------------------------------- 控制器

@interface NGPanelViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UIView *ballView;
@property (nonatomic, strong) UILabel *ballLabel;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIImpactFeedbackGenerator *haptic;
@end

@implementation NGPanelViewController

+ (BOOL)passthroughMode {
    // 收起态：整个窗口只占悬浮球大小，但保险起见仍声明穿透
    return gMode == NGPanelModeBall;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];

    [self buildBall];
    [self buildPanel];
    [self applyMode];

    // 监听配置变化（游戏侧或别处改了配置也同步 UI）
    notify_register_dispatch("ch.xxtou.nghud.reload", &(int){0},
                             dispatch_get_main_queue(), ^(int t) {
        [self reloadFromConfig];
    });
}

// ------------------------------------------------ 构建悬浮球

- (void)buildBall {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kBallSize, kBallSize)];
    v.backgroundColor = NG_BG;
    v.layer.cornerRadius = kBallSize / 2.0;
    v.layer.masksToBounds = YES;
    v.layer.borderWidth = 1.5;
    v.layer.borderColor = NG_ACCENT.CGColor;
    v.translatesAutoresizingMaskIntoConstraints = NO;

    // 毛玻璃
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *bv = [[UIVisualEffectView alloc] initWithEffect:blur];
    bv.frame = v.bounds;
    bv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [v addSubview:bv];

    UILabel *lab = [[UILabel alloc] init];
    lab.text = @"ESP";
    lab.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    lab.textAlignment = NSTextAlignmentCenter;
    lab.textColor = NG_ACCENT;
    lab.translatesAutoresizingMaskIntoConstraints = NO;
    [v addSubview:lab];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(ballTapped)];
    [v addGestureRecognizer:tap];

    [self.view addSubview:v];
    self.ballView = v;
    self.ballLabel = lab;

    [NSLayoutConstraint activateConstraints:@[
        [v.widthAnchor constraintEqualToConstant:kBallSize],
        [v.heightAnchor constraintEqualToConstant:kBallSize],
        [v.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [v.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [lab.centerXAnchor constraintEqualToAnchor:v.centerXAnchor],
        [lab.centerYAnchor constraintEqualToAnchor:v.centerYAnchor],
    ]];
}

// ------------------------------------------------ 构建面板

- (void)buildPanel {
    UIView *p = [[UIView alloc] init];
    p.backgroundColor = NG_BG;
    p.layer.cornerRadius = kCornerRadius;
    p.layer.masksToBounds = YES;
    p.layer.borderWidth = 1.0;
    p.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    p.translatesAutoresizingMaskIntoConstraints = NO;
    p.hidden = YES;
    [self.view addSubview:p];
    self.panelView = p;

    // 毛玻璃底
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *bv = [[UIVisualEffectView alloc] initWithEffect:blur];
    bv.translatesAutoresizingMaskIntoConstraints = NO;
    [p addSubview:bv];
    [NSLayoutConstraint activateConstraints:@[
        [bv.topAnchor constraintEqualToAnchor:p.topAnchor],
        [bv.bottomAnchor constraintEqualToAnchor:p.bottomAnchor],
        [bv.leadingAnchor constraintEqualToAnchor:p.leadingAnchor],
        [bv.trailingAnchor constraintEqualToAnchor:p.trailingAnchor],
    ]];

    // 标题栏
    UILabel *title = [[UILabel alloc] init];
    title.text = @"NG ESP 控制";
    title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    title.textColor = [UIColor whiteColor];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [p addSubview:title];
    self.titleLabel = title;

    // 状态标签（显示沙盒连接情况）
    UILabel *status = [[UILabel alloc] init];
    status.font = [UIFont systemFontOfSize:11];
    status.textColor = NG_DIM;
    status.translatesAutoresizingMaskIntoConstraints = NO;
    [p addSubview:status];
    self.statusLabel = status;

    // 关闭按钮
    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeBtn setTitle:@"收起" forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [closeBtn setTitleColor:NG_ACCENT forState:UIControlStateNormal];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [closeBtn addTarget:self action:@selector(collapse)
       forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:closeBtn];

    // 列表
    UITableView *tv = [[UITableView alloc] initWithFrame:CGRectZero
                                                   style:UITableViewStyleGrouped];
    tv.backgroundColor = [UIColor clearColor];
    tv.separatorStyle = UITableViewCellSeparatorStyleNone;
    tv.dataSource = self;
    tv.delegate = self;
    tv.rowHeight = kRowHeight;
    tv.sectionHeaderHeight = kHeaderHeight;
    tv.sectionFooterHeight = 8;
    tv.showsVerticalScrollIndicator = YES;
    tv.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    tv.contentInset = UIEdgeInsetsMake(0, 0, 12, 0);
    [tv registerClass:[NGRowCell class] forCellReuseIdentifier:@"row"];
    [p addSubview:tv];
    self.tableView = tv;

    // 面板高度：标题 + 所有分组
    CGFloat totalH = kTitleHeight + kGroupCount * kHeaderHeight
                   + kGroupCount * 8   // section footer
                   + [self totalRowCount] * kRowHeight + 12;
    totalH = MIN(totalH, kPanelMaxH);

    [NSLayoutConstraint activateConstraints:@[
        [p.widthAnchor constraintEqualToConstant:kPanelWidth],
        [p.heightAnchor constraintEqualToConstant:totalH],
        [p.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [p.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],

        [title.leadingAnchor constraintEqualToAnchor:p.leadingAnchor constant:18],
        [title.topAnchor constraintEqualToAnchor:p.topAnchor constant:18],
        [status.leadingAnchor constraintEqualToAnchor:p.leadingAnchor constant:18],
        [status.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
        [closeBtn.trailingAnchor constraintEqualToAnchor:p.trailingAnchor constant:-18],
        [closeBtn.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],

        [tv.topAnchor constraintEqualToAnchor:p.topAnchor constant:kTitleHeight],
        [tv.bottomAnchor constraintEqualToAnchor:p.bottomAnchor],
        [tv.leadingAnchor constraintEqualToAnchor:p.leadingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:p.trailingAnchor],
    ]];
}

- (int)totalRowCount {
    int n = 0;
    for (int i = 0; i < kGroupCount; i++) n += kGroups[i].count;
    return n;
}

// ------------------------------------------------ 交互

- (void)ballTapped {
    [self.haptic impactOccurred];
    self.mode = (gMode == NGPanelModeBall) ? NGPanelModePanel : NGPanelModeBall;
}

- (void)collapse {
    [self.haptic impactOccurred];
    self.mode = NGPanelModeBall;
}

- (void)setMode:(NGPanelMode)mode {
    gMode = mode;
    [self applyMode];
}

- (NGPanelMode)mode { return gMode; }

- (void)applyMode {
    BOOL panel = (gMode == NGPanelModePanel);
    self.ballView.hidden = panel;
    self.panelView.hidden = !panel;
    if (panel) {
        [self reloadFromConfig];
        [self.tableView reloadData];
    }
    [self refreshBallState];
}

/// 悬浮球颜色反映总开关
- (void)refreshBallState {
    BOOL master = NGGetInt(@"master", 1) != 0;
    self.ballLabel.textColor = master ? NG_ACCENT : NG_DIM;
    self.ballView.layer.borderColor = (master ? NG_ACCENT : NG_DIM).CGColor;
}

- (void)reloadFromConfig {
    [self refreshBallState];
    NSString *doc = NGFindGameDocuments();
    if (doc) {
        self.statusLabel.text = [NSString stringWithFormat:@"已连接 · %@",
                                 [[[doc stringByDeletingLastPathComponent] lastPathComponent]
                                  substringToIndex:8]];
        self.statusLabel.textColor = NG_DIM;
    } else {
        self.statusLabel.text = @"未找到游戏沙盒（游戏未安装/未运行过）";
        self.statusLabel.textColor = [UIColor colorWithRed:1.0 green:0.4 blue:0.4 alpha:1.0];
    }
    [self.tableView reloadData];
}

// ------------------------------------------------ UITableView

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return kGroupCount; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return kGroups[section].count;
}

- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)section {
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kPanelWidth, kHeaderHeight)];
    h.backgroundColor = [UIColor clearColor];
    UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(18, 12, kPanelWidth - 36, 20)];
    lab.text = [NSString stringWithUTF8String:kGroups[section].groupTitle];
    lab.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    lab.textColor = NG_DIM;
    [h addSubview:lab];
    return h;
}

- (UITableViewCell *)tableView:(UITableView *)tv
         cellForRowAtIndexPath:(NSIndexPath *)ip {
    NGRowCell *cell = [tv dequeueReusableCellWithIdentifier:@"row"
                                               forIndexPath:ip];
    const NGItem *item = &kGroups[ip.section].items[ip.row];
    NSString *key = [NSString stringWithUTF8String:item->key];

    cell.titleLabel.text = [NSString stringWithUTF8String:item->title];
    cell.key = key;
    cell.sw.on = NGGetInt(key, 1) != 0;

    // 弱引用避免循环
    __weak NGPanelViewController *weakSelf = self;
    cell.onToggle = ^(NSString *k, BOOL on) {
        NGSetInt(k, on ? 1 : 0);
        [weakSelf.haptic impactOccurred];
        [weakSelf refreshBallState];
    };
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    // 点整行也能切换
    NGRowCell *cell = (NGRowCell *)[tv cellForRowAtIndexPath:ip];
    [cell.sw setOn:!cell.sw.isOn animated:YES];
    [cell.sw sendActionsForControlEvents:UIControlEventValueChanged];
    [tv deselectRowAtIndexPath:ip animated:NO];
}

@end
