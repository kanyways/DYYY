// 消息防撤回：行为参考 DY778（https://github.com/jijiang2333/DY778）的“消息防撤回”设计，
// 按 DYYY 设置体系与运行环境重新实现。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 消息防撤回总开关（默认关闭）
FOUNDATION_EXPORT NSString *const DYYYRecallEnabledKey;
/// 撤回标记显示开关（默认开启）
FOUNDATION_EXPORT NSString *const DYYYRecallBadgeEnabledKey;
/// 撤回标记文字（默认“已撤回”，最多 12 个字符）
FOUNDATION_EXPORT NSString *const DYYYRecallBadgeTextKey;
/// 撤回记录发生变化（新捕获 / 标记为已撤回 / 本地记录更新）
FOUNDATION_EXPORT NSNotificationName const DYYYRecallDidChangeNotification;

/// 注册消息防撤回相关默认值（幂等）
FOUNDATION_EXPORT void DYYYRecallEnsureDefaults(void);
/// 总开关当前是否开启
FOUNDATION_EXPORT BOOL DYYYRecallIsEnabled(void);
/// 是否显示撤回标记
FOUNDATION_EXPORT BOOL DYYYRecallBadgeEnabled(void);
/// 规整后的撤回标记文字
FOUNDATION_EXPORT NSString *DYYYRecallBadgeText(void);
/// 启动消息防撤回：注册默认值并安装运行时 hook（幂等，可重复调用）
FOUNDATION_EXPORT void DYYYRecallStart(void);

/// 安全读取属性 / 字典键：对象未实现对应 getter 或读取抛异常时返回 nil
FOUNDATION_EXPORT id _Nullable DYYYRecallRead(id _Nullable object, NSString *key);
/// 把 NSString / NSNumber 转为字符串；其他类型返回 nil
FOUNDATION_EXPORT NSString *_Nullable DYYYRecallString(id _Nullable value);
/// 规整账号、会话、消息等标识：去除空白，空串或 "0" 返回 nil
FOUNDATION_EXPORT NSString *_Nullable DYYYRecallNormalizedIdentifier(id _Nullable value);
/// 当前官方登录账号 UID（未登录或读取失败返回 nil）
FOUNDATION_EXPORT NSString *_Nullable DYYYRecallCurrentAccountID(void);
/// 生成 (account, conversation, messageID) 组合键；任一为空返回 nil
FOUNDATION_EXPORT NSString *_Nullable DYYYRecallRecordKey(NSString *account, NSString *conversation, NSString *messageID);
/// 转为可 JSON 序列化的不可变字典（递归深度 32，NSData 转 base64）
FOUNDATION_EXPORT NSDictionary *_Nullable DYYYRecallJSONSafeDictionary(id _Nullable value);

/// 本地撤回记录（一条消息对应一条记录）
@interface DYYYRecallRecord : NSObject <NSCopying>
@property(nonatomic, copy) NSString *key;
@property(nonatomic, copy) NSString *account;
@property(nonatomic, copy) NSString *conversation;
@property(nonatomic, copy, nullable) NSString *messageID;
@property(nonatomic, copy, nullable) NSString *serverID;
@property(nonatomic, copy, nullable) NSString *sender;
@property(nonatomic) NSTimeInterval createdAt;
@property(nonatomic) NSTimeInterval recalledAt;
@property(nonatomic) BOOL recalled;
@property(nonatomic) BOOL available;
@property(nonatomic, copy, nullable) NSDictionary *content;
@property(nonatomic) NSTimeInterval updatedAt;

/// 序列化为 JSON 字典
- (NSDictionary *)dictionaryRepresentation;
/// 从 JSON 字典恢复；字段缺失或类型不符时尽量容错
+ (nullable instancetype)recordWithDictionary:(NSDictionary *)dictionary;
@end

NS_ASSUME_NONNULL_END
