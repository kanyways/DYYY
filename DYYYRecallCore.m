#import "DYYYRecallCore.h"
#import "DYYYUtils.h"
#import <objc/message.h>
#import <objc/runtime.h>

NSString *const DYYYRecallEnabledKey = @"DYYYRecallEnabled";
NSString *const DYYYRecallBadgeEnabledKey = @"DYYYRecallBadgeEnabled";
NSString *const DYYYRecallBadgeTextKey = @"DYYYRecallBadgeText";
NSNotificationName const DYYYRecallDidChangeNotification = @"DYYYRecallDidChange";

#pragma mark - Settings

void DYYYRecallEnsureDefaults(void) {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        DYYYRecallEnabledKey: @NO,
        DYYYRecallBadgeEnabledKey: @YES,
        DYYYRecallBadgeTextKey: @"已撤回",
    }];
}

BOOL DYYYRecallIsEnabled(void) {
    return DYYYGetBool(DYYYRecallEnabledKey);
}

BOOL DYYYRecallBadgeEnabled(void) {
    return DYYYGetBool(DYYYRecallBadgeEnabledKey);
}

static NSString *DYYYRecallNormalizedMarker(NSString *value, NSString *fallback) {
    if (![value isKindOfClass:NSString.class]) {
        return fallback;
    }
    NSArray<NSString *> *parts = [value componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *nonEmpty = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length > 0) {
            [nonEmpty addObject:part];
        }
    }
    NSString *singleLine = [nonEmpty componentsJoinedByString:@" "];
    NSMutableString *text = [NSMutableString string];
    __block NSUInteger count = 0;
    [singleLine enumerateSubstringsInRange:NSMakeRange(0, singleLine.length)
                                   options:NSStringEnumerationByComposedCharacterSequences
                                usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
                                  if (count >= 12) {
                                      *stop = YES;
                                      return;
                                  }
                                  count++;
                                  [text appendString:substring];
                                }];
    return text.length > 0 ? text : fallback;
}

NSString *DYYYRecallBadgeText(void) {
    return DYYYRecallNormalizedMarker(DYYYGetString(DYYYRecallBadgeTextKey), @"已撤回");
}

#pragma mark - Safe value access

id DYYYRecallRead(id object, NSString *key) {
    if (!object || object == NSNull.null || key.length == 0) {
        return nil;
    }
    if ([object isKindOfClass:NSDictionary.class]) {
        id value = ((NSDictionary *)object)[key];
        return value == NSNull.null ? nil : value;
    }
    SEL getter = NSSelectorFromString(key);
    NSString *capitalized = [key stringByReplacingCharactersInRange:NSMakeRange(0, 1)
                                                          withString:[key substringToIndex:1].uppercaseString];
    SEL booleanGetter = NSSelectorFromString([@"is" stringByAppendingString:capitalized]);
    if (![object respondsToSelector:getter] && ![object respondsToSelector:booleanGetter]) {
        return nil;
    }
    @try {
        id value = [object valueForKey:key];
        return value == NSNull.null ? nil : value;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

NSString *DYYYRecallString(id value) {
    if ([value isKindOfClass:NSString.class]) {
        return value;
    }
    if ([value isKindOfClass:NSNumber.class]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

NSString *DYYYRecallNormalizedIdentifier(id value) {
    NSString *string = DYYYRecallString(value);
    if (string.length == 0) {
        string = [value isKindOfClass:NSURL.class] ? [(NSURL *)value absoluteString] : nil;
    }
    NSString *trimmed = [string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0 || [trimmed isEqualToString:@"0"]) {
        return nil;
    }
    return trimmed;
}

NSString *DYYYRecallRecordKey(NSString *account, NSString *conversation, NSString *messageID) {
    if (account.length == 0 || conversation.length == 0 || messageID.length == 0) {
        return nil;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[ account, conversation, messageID ] options:0 error:nil];
    if (!data) {
        return nil;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSString *DYYYRecallCurrentAccountID(void) {
    Class serviceClass = NSClassFromString(@"AWEUserService");
    SEL sharedSelector = NSSelectorFromString(@"sharedService");
    Method method = class_getClassMethod(serviceClass, sharedSelector);
    if (!method) {
        return nil;
    }
    @try {
        id service = ((id (*)(id, SEL))objc_msgSend)(serviceClass, sharedSelector);
        if (!service) {
            return nil;
        }
        NSString *userID = DYYYRecallNormalizedIdentifier(DYYYRecallRead(service, @"userID"));
        if (userID.length > 0) {
            return userID;
        }
        id currentUser = DYYYRecallRead(service, @"currentLoginUser");
        return DYYYRecallNormalizedIdentifier(DYYYRecallRead(currentUser, @"userID"));
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

#pragma mark - JSON safety

static id DYYYRecallJSONValue(id value, NSUInteger depth) {
    if (!value || value == NSNull.null) {
        return NSNull.null;
    }
    if (depth > 32) {
        return @{@"_unavailable": @"nesting limit"};
    }
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) {
        return value;
    }
    if ([value isKindOfClass:NSDate.class]) {
        return @([(NSDate *)value timeIntervalSince1970]);
    }
    if ([value isKindOfClass:NSURL.class]) {
        return [(NSURL *)value absoluteString] ?: @"";
    }
    if ([value isKindOfClass:NSData.class]) {
        return @{@"_encoding": @"base64", @"data": [(NSData *)value base64EncodedStringWithOptions:0]};
    }
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *result = [NSMutableArray array];
        for (id item in (NSArray *)value) {
            [result addObject:DYYYRecallJSONValue(item, depth + 1)];
        }
        return result;
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        [(NSDictionary *)value enumerateKeysAndObjectsUsingBlock:^(id key, id obj, __unused BOOL *stop) {
          NSString *name = [key isKindOfClass:NSString.class] ? key : [key description];
          if (name.length > 0) {
              result[name] = DYYYRecallJSONValue(obj, depth + 1);
          }
        }];
        return result;
    }
    return @{@"_class": NSStringFromClass([value class]) ?: @"", @"_description": [value description] ?: @""};
}

NSDictionary *DYYYRecallJSONSafeDictionary(id value) {
    if (![value isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    @try {
        id result = DYYYRecallJSONValue(value, 0);
        if (![result isKindOfClass:NSDictionary.class]) {
            return nil;
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
        if (!data) {
            return nil;
        }
        id roundTrip = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        return [roundTrip isKindOfClass:NSDictionary.class] ? [roundTrip copy] : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

#pragma mark - Record

@implementation DYYYRecallRecord

- (instancetype)init {
    if ((self = [super init])) {
        _recalledAt = 0;
        _createdAt = 0;
        _updatedAt = 0;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    DYYYRecallRecord *copy = [[[self class] allocWithZone:zone] init];
    copy.key = self.key;
    copy.account = self.account;
    copy.conversation = self.conversation;
    copy.messageID = self.messageID;
    copy.serverID = self.serverID;
    copy.sender = self.sender;
    copy.createdAt = self.createdAt;
    copy.recalledAt = self.recalledAt;
    copy.recalled = self.recalled;
    copy.available = self.available;
    copy.content = self.content;
    copy.updatedAt = self.updatedAt;
    return copy;
}

- (NSDictionary *)dictionaryRepresentation {
    return @{
        @"key": self.key ?: @"",
        @"account": self.account ?: @"",
        @"conversation": self.conversation ?: @"",
        @"messageID": self.messageID ?: @"",
        @"serverID": self.serverID ?: @"",
        @"sender": self.sender ?: @"",
        @"createdAt": @(self.createdAt),
        @"recalledAt": @(self.recalledAt),
        @"recalled": @(self.recalled),
        @"available": @(self.available),
        @"content": self.content ?: @{},
        @"updatedAt": @(self.updatedAt),
    };
}

static NSTimeInterval DYYYRecallReadDouble(NSDictionary *dictionary, NSString *key) {
    id value = dictionary[key];
    if ([value isKindOfClass:NSNumber.class]) {
        return [(NSNumber *)value doubleValue];
    }
    return 0;
}

+ (instancetype)recordWithDictionary:(NSDictionary *)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    DYYYRecallRecord *record = [[self alloc] init];
    record.key = DYYYRecallString(dictionary[@"key"]) ?: @"";
    record.account = DYYYRecallString(dictionary[@"account"]) ?: @"";
    record.conversation = DYYYRecallString(dictionary[@"conversation"]) ?: @"";
    record.messageID = DYYYRecallString(dictionary[@"messageID"]);
    record.serverID = DYYYRecallString(dictionary[@"serverID"]);
    record.sender = DYYYRecallString(dictionary[@"sender"]);
    record.createdAt = DYYYRecallReadDouble(dictionary, @"createdAt");
    record.recalledAt = DYYYRecallReadDouble(dictionary, @"recalledAt");
    record.recalled = [dictionary[@"recalled"] respondsToSelector:@selector(boolValue)] ? [dictionary[@"recalled"] boolValue] : NO;
    record.available = [dictionary[@"available"] respondsToSelector:@selector(boolValue)] ? [dictionary[@"available"] boolValue] : NO;
    record.content = DYYYRecallJSONSafeDictionary(dictionary[@"content"]);
    record.updatedAt = DYYYRecallReadDouble(dictionary, @"updatedAt");
    if (record.key.length == 0) {
        record.key = DYYYRecallRecordKey(record.account, record.conversation, record.messageID) ?: @"";
    }
    if (record.key.length == 0) {
        return nil;
    }
    if (!record.available) {
        record.content = nil;
    }
    return record;
}

@end
