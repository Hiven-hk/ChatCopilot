#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 极简 librime 桥接（M1）：初始化 + 部署 + 输入拼音取候选 + 上屏提交。
/// 真正的键盘 UI 接入在 M2；这里先提供 probePinyin 供键盘内自检（长按「中/英」触发）。
@interface RimeBridge : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL isReady;
@property (nonatomic, readonly, copy, nullable) NSString *lastError;

/// 启动引擎并部署方案（阻塞，请在后台线程调用；首次部署编译词库可能数秒）。
/// @param shared 内置的 SharedSupport（含 default.yaml、opencc/、wanxiang-mini 方案等）
/// @param user   键盘沙盒内可写目录（如 Documents/Rime）
- (BOOL)startWithSharedDataDir:(NSString *)shared userDataDir:(NSString *)user;

/// 自检：把拼音逐字母喂给引擎，返回当前候选列表（最多 10 个），并清空组合。
- (NSArray<NSString *> *)probePinyin:(NSString *)pinyin;

@end

NS_ASSUME_NONNULL_END
