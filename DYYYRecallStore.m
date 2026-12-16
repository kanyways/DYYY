#import "DYYYRecallStore.h"
#import <sqlite3.h>

@interface DYYYRecallStore () {
    sqlite3 *_database;
    dispatch_queue_t _databaseQueue;
    NSMutableDictionary<NSString *, DYYYRecallRecord *> *_records;
}
@property(nonatomic, readwrite, copy) NSString *databasePath;
@end

@implementation DYYYRecallStore

+ (instancetype)sharedStore {
    static DYYYRecallStore *store = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      store = [[self alloc] init];
    });
    return store;
}

- (instancetype)init {
    if ((self = [super init])) {
        _records = [NSMutableDictionary dictionary];
        _databaseQueue = dispatch_queue_create("com.dyyy.recall.store", DISPATCH_QUEUE_SERIAL);
        NSArray<NSString *> *directories =
            NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
        NSString *baseDirectory = directories.firstObject ?: NSTemporaryDirectory();
        NSString *directory = [baseDirectory stringByAppendingPathComponent:@"DYYYRecall"];
        _databasePath = [[directory stringByAppendingPathComponent:@"recall.sqlite"] copy];
        dispatch_sync(_databaseQueue, ^{
          [self openDatabaseAndLoadRecords];
        });
    }
    return self;
}

- (void)dealloc {
    if (_database) {
        sqlite3_close_v2(_database);
        _database = NULL;
    }
}

#pragma mark - SQLite

- (void)openDatabaseAndLoadRecords {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSString *directory = self.databasePath.stringByDeletingLastPathComponent;
    [fileManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];

    if (sqlite3_open_v2(self.databasePath.fileSystemRepresentation, &_database,
                        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) {
        if (_database) {
            sqlite3_close_v2(_database);
            _database = NULL;
        }
        return;
    }
    sqlite3_busy_timeout(_database, 2000);
    sqlite3_exec(_database, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;", NULL, NULL, NULL);
    const char *schema =
        "CREATE TABLE IF NOT EXISTS recall_messages("
        "key TEXT PRIMARY KEY NOT NULL,"
        "account TEXT NOT NULL,"
        "conversation TEXT NOT NULL,"
        "server_id TEXT,"
        "recalled INTEGER NOT NULL DEFAULT 0,"
        "available INTEGER NOT NULL DEFAULT 0,"
        "updated_at REAL NOT NULL DEFAULT 0,"
        "payload BLOB NOT NULL);"
        "CREATE INDEX IF NOT EXISTS idx_recall_messages_account_conversation "
        "ON recall_messages(account, conversation);"
        "CREATE INDEX IF NOT EXISTS idx_recall_messages_server "
        "ON recall_messages(account, conversation, server_id);";
    sqlite3_exec(_database, schema, NULL, NULL, NULL);

    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(_database, "SELECT payload FROM recall_messages ORDER BY updated_at ASC", -1, &statement, NULL) ==
        SQLITE_OK) {
        while (sqlite3_step(statement) == SQLITE_ROW) {
            const void *bytes = sqlite3_column_blob(statement, 0);
            int length = sqlite3_column_bytes(statement, 0);
            if (!bytes || length <= 0) {
                continue;
            }
            NSData *payload = [NSData dataWithBytes:bytes length:(NSUInteger)length];
            NSDictionary *dictionary = [NSJSONSerialization JSONObjectWithData:payload options:0 error:nil];
            DYYYRecallRecord *record = [DYYYRecallRecord recordWithDictionary:dictionary];
            if (record) {
                _records[record.key] = record;
            }
        }
    }
    sqlite3_finalize(statement);
}

- (void)persistRecord:(DYYYRecallRecord *)record payload:(NSData *)payload {
    if (!_database || !record || !payload) {
        return;
    }
    const char *sql =
        "INSERT INTO recall_messages(key,account,conversation,server_id,recalled,available,updated_at,payload) "
        "VALUES(?,?,?,?,?,?,?,?) "
        "ON CONFLICT(key) DO UPDATE SET account=excluded.account,conversation=excluded.conversation,"
        "server_id=excluded.server_id,recalled=excluded.recalled,available=excluded.available,"
        "updated_at=excluded.updated_at,payload=excluded.payload "
        "WHERE excluded.updated_at >= recall_messages.updated_at";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(_database, sql, -1, &statement, NULL) != SQLITE_OK) {
        return;
    }
    sqlite3_bind_text(statement, 1, record.key.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 2, record.account.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 3, record.conversation.UTF8String, -1, SQLITE_TRANSIENT);
    if (record.serverID.length > 0) {
        sqlite3_bind_text(statement, 4, record.serverID.UTF8String, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(statement, 4);
    }
    sqlite3_bind_int(statement, 5, record.recalled ? 1 : 0);
    sqlite3_bind_int(statement, 6, record.available ? 1 : 0);
    sqlite3_bind_double(statement, 7, record.updatedAt);
    sqlite3_bind_blob(statement, 8, payload.bytes, (int)payload.length, SQLITE_TRANSIENT);
    sqlite3_step(statement);
    sqlite3_finalize(statement);
}

- (void)deleteRecordsForAccount:(NSString *)account conversation:(nullable NSString *)conversation {
    if (!_database || account.length == 0) {
        return;
    }
    const char *sql = conversation.length > 0 ? "DELETE FROM recall_messages WHERE account=? AND conversation=?"
                                               : "DELETE FROM recall_messages WHERE account=?";
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(_database, sql, -1, &statement, NULL) != SQLITE_OK) {
        return;
    }
    sqlite3_bind_text(statement, 1, account.UTF8String, -1, SQLITE_TRANSIENT);
    if (conversation.length > 0) {
        sqlite3_bind_text(statement, 2, conversation.UTF8String, -1, SQLITE_TRANSIENT);
    }
    sqlite3_step(statement);
    sqlite3_finalize(statement);
}

#pragma mark - Merge

static DYYYRecallRecord *DYYYRecallMergedRecord(DYYYRecallRecord *existing, DYYYRecallRecord *incoming) {
    if (!existing) {
        DYYYRecallRecord *result = [incoming copy];
        if (result.recalled && result.recalledAt <= 0) {
            result.recalledAt = NSDate.date.timeIntervalSince1970;
        }
        if (!result.available) {
            result.content = nil;
        }
        return result;
    }

    DYYYRecallRecord *result = [incoming copy];
    result.key = existing.key;
    result.account = existing.account.length > 0 ? existing.account : incoming.account;
    result.conversation = existing.conversation.length > 0 ? existing.conversation : incoming.conversation;
    result.messageID = incoming.messageID.length > 0 ? incoming.messageID : existing.messageID;
    result.serverID = incoming.serverID.length > 0 ? incoming.serverID : existing.serverID;
    result.sender = incoming.sender.length > 0 ? incoming.sender : existing.sender;
    result.createdAt = incoming.createdAt > 0 ? incoming.createdAt : existing.createdAt;

    BOOL recalled = existing.recalled || incoming.recalled;
    result.recalled = recalled;
    if (recalled) {
        // 一旦撤回，优先保留最早捕获到的可用原文，后续隐藏内容不能覆盖它。
        if (existing.available && existing.content.count > 0) {
            result.available = YES;
            result.content = existing.content;
        } else if (incoming.available && incoming.content.count > 0) {
            result.available = YES;
            result.content = incoming.content;
        } else {
            result.available = existing.available || incoming.available;
            result.content = existing.content ?: incoming.content;
            if (!result.available) {
                result.content = nil;
            }
        }
        NSTimeInterval oldTime = existing.recalledAt;
        NSTimeInterval newTime = incoming.recalledAt;
        if (oldTime > 0 && newTime > 0) {
            result.recalledAt = MIN(oldTime, newTime);
        } else {
            result.recalledAt = oldTime > 0 ? oldTime : newTime;
        }
        if (result.recalledAt <= 0) {
            result.recalledAt = NSDate.date.timeIntervalSince1970;
        }
    } else {
        if (incoming.available && incoming.content.count > 0) {
            result.available = YES;
            result.content = incoming.content;
        } else if (existing.available && existing.content.count > 0) {
            result.available = YES;
            result.content = existing.content;
        } else {
            result.available = NO;
            result.content = nil;
        }
        result.recalledAt = 0;
    }
    return result;
}

#pragma mark - Public API

- (DYYYRecallRecord *)recordForKey:(NSString *)key {
    if (key.length == 0) {
        return nil;
    }
    @synchronized (self) {
        return [_records[key] copy];
    }
}

- (DYYYRecallRecord *)recordForAccount:(NSString *)account
                          conversation:(NSString *)conversation
                             messageID:(nullable NSString *)messageID
                              serverID:(nullable NSString *)serverID {
    if (account.length == 0 || conversation.length == 0) {
        return nil;
    }
    NSString *key = DYYYRecallRecordKey(account, conversation, messageID ?: @"");
    @synchronized (self) {
        if (key.length > 0 && _records[key]) {
            return [_records[key] copy];
        }
        if (serverID.length > 0) {
            DYYYRecallRecord *best = nil;
            for (DYYYRecallRecord *record in _records.allValues) {
                if (![record.account isEqualToString:account] ||
                    ![record.conversation isEqualToString:conversation] ||
                    ![record.serverID isEqualToString:serverID]) {
                    continue;
                }
                if (!best || (record.recalled && !best.recalled) ||
                    (record.recalled == best.recalled && record.available && !best.available)) {
                    best = record;
                }
            }
            if (best) {
                return [best copy];
            }
        }
    }
    return nil;
}

- (DYYYRecallRecord *)saveRecord:(DYYYRecallRecord *)record {
    if (!record || record.key.length == 0 || record.account.length == 0 || record.conversation.length == 0) {
        return record;
    }
    DYYYRecallRecord *merged = nil;
    @synchronized (self) {
        DYYYRecallRecord *existing = _records[record.key];
        merged = DYYYRecallMergedRecord(existing, record);
        merged.updatedAt = NSDate.date.timeIntervalSince1970;
        _records[merged.key] = [merged copy];
        DYYYRecallRecord *snapshot = [merged copy];
        NSData *payload = [NSJSONSerialization dataWithJSONObject:[snapshot dictionaryRepresentation] options:0 error:nil];
        if (payload) {
            // 在锁内入队，保证同一记录的落盘顺序与内存合并顺序一致。
            dispatch_async(_databaseQueue, ^{
              [self persistRecord:snapshot payload:payload];
            });
        }
    }
    return [merged copy];
}

- (NSArray<DYYYRecallRecord *> *)recordsForAccount:(NSString *)account conversation:(nullable NSString *)conversation {
    if (account.length == 0) {
        return @[];
    }
    NSMutableArray<DYYYRecallRecord *> *result = [NSMutableArray array];
    @synchronized (self) {
        for (DYYYRecallRecord *record in _records.allValues) {
            if (![record.account isEqualToString:account]) {
                continue;
            }
            if (conversation.length > 0 && ![record.conversation isEqualToString:conversation]) {
                continue;
            }
            [result addObject:[record copy]];
        }
    }
    [result sortUsingComparator:^NSComparisonResult(DYYYRecallRecord *left, DYYYRecallRecord *right) {
      if (left.recalledAt == right.recalledAt) {
          if (left.updatedAt == right.updatedAt) {
              return NSOrderedSame;
          }
          return left.updatedAt > right.updatedAt ? NSOrderedAscending : NSOrderedDescending;
      }
      return left.recalledAt > right.recalledAt ? NSOrderedAscending : NSOrderedDescending;
    }];
    return [result copy];
}

- (void)removeRecordsForAccount:(NSString *)account conversation:(nullable NSString *)conversation {
    if (account.length == 0) {
        return;
    }
    @synchronized (self) {
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (DYYYRecallRecord *record in _records.allValues) {
            if ([record.account isEqualToString:account] &&
                (conversation.length == 0 || [record.conversation isEqualToString:conversation])) {
                [keys addObject:record.key];
            }
        }
        [_records removeObjectsForKeys:keys];
    }
    dispatch_async(_databaseQueue, ^{
      [self deleteRecordsForAccount:account conversation:conversation];
    });
}

@end
