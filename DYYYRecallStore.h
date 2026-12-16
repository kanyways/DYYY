// 消息防撤回本地存储：SQLite 落盘 + 内存缓存（读路径不碰磁盘）。
#import "DYYYRecallCore.h"

NS_ASSUME_NONNULL_BEGIN

@interface DYYYRecallStore : NSObject

/// 全局存储单例（首次访问时打开数据库并加载已有记录）
+ (instancetype)sharedStore;

/// SQLite 数据库路径（持久目录，不随缓存清理删除）
@property(nonatomic, readonly, copy) NSString *databasePath;

/// 按记录键读取（内存缓存，线程安全）
- (nullable DYYYRecallRecord *)recordForKey:(NSString *)key;

/// 按消息标识读取：先按组合键查找，再按 serverID 回退（兼容消息标识变化）
- (nullable DYYYRecallRecord *)recordForAccount:(NSString *)account
                                   conversation:(NSString *)conversation
                                      messageID:(nullable NSString *)messageID
                                       serverID:(nullable NSString *)serverID;

/// 合并并保存记录：内存立即生效，SQLite 异步落盘；返回合并后的记录副本
- (DYYYRecallRecord *)saveRecord:(DYYYRecallRecord *)record;

/// 某账号（可限定会话）下的全部记录，按撤回时间倒序
- (NSArray<DYYYRecallRecord *> *)recordsForAccount:(NSString *)account conversation:(nullable NSString *)conversation;

/// 删除某账号（可限定会话）下的记录
- (void)removeRecordsForAccount:(NSString *)account conversation:(nullable NSString *)conversation;

@end

NS_ASSUME_NONNULL_END
