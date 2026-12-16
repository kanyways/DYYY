// 消息防撤回：运行时 hook、消息观察与聊天列表撤回标记。
// 行为参考 DY778（https://github.com/jijiang2333/DY778）的“消息防撤回”设计，按 DYYY 结构重新实现。
#import "DYYYRecallCore.h"
#import "DYYYRecallStore.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DYYYRecallHidedContentText = @"Recall Content Hided";

#pragma mark - Re-entry guard

typedef NS_ENUM(unsigned int, DYYYRecallOperation) {
    DYYYRecallOperationReadContent = 1,
    DYYYRecallOperationReadRecalled,
    DYYYRecallOperationWriteContent,
    DYYYRecallOperationWriteRecalled,
    DYYYRecallOperationWriteRecalledContent,
    DYYYRecallOperationApply,
    DYYYRecallOperationApplyV2,
};

typedef struct DYYYRecallFrame {
    const void *object;
    DYYYRecallOperation operation;
    struct DYYYRecallFrame *previous;
} DYYYRecallFrame;

static __thread DYYYRecallFrame *DYYYRecallFrameTop = NULL;

static BOOL DYYYRecallFrameContains(const void *object, DYYYRecallOperation operation) {
    for (DYYYRecallFrame *frame = DYYYRecallFrameTop; frame; frame = frame->previous) {
        if (frame->object == object && frame->operation == operation) {
            return YES;
        }
    }
    return NO;
}

static BOOL DYYYRecallFrameIsMutating(const void *object) {
    for (DYYYRecallFrame *frame = DYYYRecallFrameTop; frame; frame = frame->previous) {
        if (frame->object == object && frame->operation >= DYYYRecallOperationWriteContent) {
            return YES;
        }
    }
    return NO;
}

static void DYYYRecallPushFrame(id message, DYYYRecallOperation operation, DYYYRecallFrame *frame);
static void DYYYRecallPopFrame(DYYYRecallFrame *frame);

#pragma mark - Message state

@interface DYYYRecallMessageState : NSObject
@property(atomic, strong) DYYYRecallRecord *record;
@property(atomic, strong) NSDictionary *capturedContent;
@property(atomic) BOOL recalled;
@property(atomic) BOOL rawRecalled;
@property(atomic) BOOL outgoing;
@property(atomic, copy) NSString *account;
@property(atomic, copy) NSString *conversation;
@property(atomic, copy) NSString *messageID;
@property(atomic, copy) NSString *serverID;
@property(atomic, copy) NSString *sender;
@end

@implementation DYYYRecallMessageState
@end

static char kDYYYRecallMessageStateKey;

static DYYYRecallMessageState *DYYYRecallStateForMessage(id message, BOOL create) {
    if (!message) {
        return nil;
    }
    DYYYRecallMessageState *state = objc_getAssociatedObject(message, &kDYYYRecallMessageStateKey);
    if (state || !create) {
        return state;
    }
    @synchronized (message) {
        state = objc_getAssociatedObject(message, &kDYYYRecallMessageStateKey);
        if (!state) {
            state = [DYYYRecallMessageState new];
            objc_setAssociatedObject(message, &kDYYYRecallMessageStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    return state;
}

#pragma mark - Original implementations

static id (*DYYYRecallOriginalContent)(id, SEL) = NULL;
static void (*DYYYRecallOriginalSetContent)(id, SEL, id) = NULL;
static BOOL (*DYYYRecallOriginalRecalled)(id, SEL) = NULL;
static void (*DYYYRecallOriginalSetRecalled)(id, SEL, BOOL) = NULL;
static void (*DYYYRecallOriginalSetRecalledContent)(id, SEL, id) = NULL;
static void (*DYYYRecallOriginalApply)(id, SEL, id) = NULL;
static void (*DYYYRecallOriginalApplyV2)(id, SEL, id) = NULL;

#pragma mark - Helpers

static BOOL DYYYRecallContentAvailable(id content) {
    if (![content isKindOfClass:NSDictionary.class] || [(NSDictionary *)content count] == 0) {
        return NO;
    }
    id text = ((NSDictionary *)content)[@"text"];
    return !([text isKindOfClass:NSString.class] && [(NSString *)text isEqualToString:DYYYRecallHidedContentText]);
}

static BOOL DYYYRecallIsHidedContent(id content) {
    if (![content isKindOfClass:NSDictionary.class]) {
        return NO;
    }
    id text = ((NSDictionary *)content)[@"text"];
    return [text isKindOfClass:NSString.class] && [(NSString *)text isEqualToString:DYYYRecallHidedContentText];
}

static NSTimeInterval DYYYRecallNormalizeTimestamp(double value) {
    if (!isfinite(value) || value <= 0) {
        return 0;
    }
    if (value > 100000000000.0) {
        value /= 1000.0;
    }
    if (value > 4133980800.0) {
        return 0;
    }
    return value;
}

static NSTimeInterval DYYYRecallTimestampFromValue(id value) {
    if ([value isKindOfClass:NSDate.class]) {
        return DYYYRecallNormalizeTimestamp([(NSDate *)value timeIntervalSince1970]);
    }
    if ([value isKindOfClass:NSNumber.class]) {
        return DYYYRecallNormalizeTimestamp([(NSNumber *)value doubleValue]);
    }
    return 0;
}

static NSTimeInterval DYYYRecallMessageCreatedAt(id message) {
    NSTimeInterval value = DYYYRecallTimestampFromValue(DYYYRecallRead(message, @"createdAt"));
    if (value > 0) {
        return value;
    }
    value = DYYYRecallTimestampFromValue(DYYYRecallRead(message, @"serverCreatedAt"));
    if (value > 0) {
        return value;
    }
    return DYYYRecallTimestampFromValue(DYYYRecallRead(message, @"createTime"));
}

static NSString *DYYYRecallConversationForMessage(id message, DYYYRecallMessageState *state) {
    NSString *conversation = DYYYRecallNormalizedIdentifier(DYYYRecallRead(message, @"belongingConversationIdentifier"));
    if (conversation.length > 0) {
        return conversation;
    }
    conversation = DYYYRecallNormalizedIdentifier(DYYYRecallRead(message, @"conversationID"));
    if (conversation.length > 0) {
        return conversation;
    }
    return state.conversation;
}

static void DYYYRecallScheduleChangeNotification(void) {
    static BOOL scheduled = NO;
    @synchronized ([DYYYRecallStore class]) {
        if (scheduled) {
            return;
        }
        scheduled = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      @synchronized ([DYYYRecallStore class]) {
          scheduled = NO;
      }
      [NSNotificationCenter.defaultCenter postNotificationName:DYYYRecallDidChangeNotification object:nil];
    });
}

#pragma mark - Observation / persistence

static void DYYYRecallObserveMessage(id message) {
    if (!message || !DYYYRecallIsEnabled()) {
        return;
    }
    Class messageClass = NSClassFromString(@"TIMXOMessage");
    if (messageClass && ![message isKindOfClass:messageClass]) {
        return;
    }

    DYYYRecallMessageState *state = DYYYRecallStateForMessage(message, YES);
    if (!state) {
        return;
    }

    NSString *account = state.account.length > 0 ? state.account : DYYYRecallCurrentAccountID();
    if (account.length == 0) {
        return;
    }
    NSString *conversation = DYYYRecallConversationForMessage(message, state);
    NSString *sender = DYYYRecallNormalizedIdentifier(DYYYRecallRead(message, @"sender"));
    if (sender.length == 0) {
        sender = DYYYRecallNormalizedIdentifier(DYYYRecallRead(message, @"fromUid"));
    }
    if (sender.length == 0) {
        sender = state.sender;
    }
    state.account = account;
    if (conversation.length > 0) {
        state.conversation = conversation;
    }
    if (sender.length > 0) {
        state.sender = sender;
    }

    BOOL incoming = sender.length > 0 && ![sender isEqualToString:account];
    state.outgoing = !incoming;
    if (!incoming || conversation.length == 0) {
        return;
    }

    NSString *serverID = DYYYRecallNormalizedIdentifier(DYYYRecallRead(message, @"serverMessageID"));
    NSString *messageID = serverID.length > 0 ? serverID : DYYYRecallNormalizedIdentifier(DYYYRecallRead(message, @"identifier"));
    if (messageID.length == 0) {
        messageID = DYYYRecallNormalizedIdentifier(DYYYRecallRead(message, @"messageID"));
    }
    if (messageID.length == 0) {
        return;
    }
    state.messageID = messageID;
    state.serverID = serverID;
    NSString *key = DYYYRecallRecordKey(account, conversation, messageID);
    if (key.length == 0) {
        return;
    }

    DYYYRecallStore *store = [DYYYRecallStore sharedStore];
    DYYYRecallRecord *existing = state.record;
    if (!existing) {
        existing = [store recordForAccount:account conversation:conversation messageID:messageID serverID:serverID];
    }
    if (existing.recalled && existing.available && existing.content.count > 0) {
        state.record = existing;
        state.recalled = YES;
        state.capturedContent = existing.content;
        return;
    }

    NSDictionary *rawContent = nil;
    BOOL rawRecalled = NO;
    if (DYYYRecallOriginalContent) {
        DYYYRecallFrame frame;
        DYYYRecallPushFrame(message, DYYYRecallOperationReadContent, &frame);
        @try {
            rawContent = DYYYRecallOriginalContent(message, @selector(content));
        } @finally {
            DYYYRecallPopFrame(&frame);
        }
    }
    if (DYYYRecallOriginalRecalled) {
        DYYYRecallFrame frame;
        DYYYRecallPushFrame(message, DYYYRecallOperationReadRecalled, &frame);
        @try {
            rawRecalled = DYYYRecallOriginalRecalled(message, @selector(recalled));
        } @finally {
            DYYYRecallPopFrame(&frame);
        }
    }
    id recalledContent = DYYYRecallRead(message, @"recalledContent");

    BOOL recalled = rawRecalled || DYYYRecallIsHidedContent(rawContent) || state.recalled ||
                    (existing != nil && existing.recalled);
    NSDictionary *captured = state.capturedContent;
    if (captured.count == 0 && DYYYRecallContentAvailable(rawContent)) {
        captured = DYYYRecallJSONSafeDictionary(rawContent);
    }
    if (captured.count == 0 && DYYYRecallContentAvailable(recalledContent)) {
        captured = DYYYRecallJSONSafeDictionary(recalledContent);
    }
    if (captured.count > 0) {
        state.capturedContent = captured;
    }
    if (recalled) {
        state.recalled = YES;
    }

    DYYYRecallRecord *record = existing ? [existing copy] : [[DYYYRecallRecord alloc] init];
    record.key = key;
    record.account = account;
    record.conversation = conversation;
    record.messageID = messageID;
    record.serverID = serverID.length > 0 ? serverID : record.serverID;
    record.sender = sender.length > 0 ? sender : record.sender;
    if (record.createdAt <= 0) {
        record.createdAt = DYYYRecallMessageCreatedAt(message);
    }
    record.recalled = recalled;
    if (state.capturedContent.count > 0 && (!record.available || !record.recalled || record.content.count == 0)) {
        record.content = state.capturedContent;
        record.available = YES;
    }
    if (record.recalled) {
        if (!state.capturedContent && record.available && record.content.count > 0) {
            state.capturedContent = record.content;
        }
        if (record.recalledAt <= 0) {
            record.recalledAt = NSDate.date.timeIntervalSince1970;
        }
    } else {
        record.recalledAt = 0;
    }

    BOOL changed = existing == nil ||
                   existing.recalled != record.recalled ||
                   existing.available != record.available ||
                   ![existing.content isEqual:record.content] ||
                   ![existing.sender isEqual:record.sender] ||
                   ![existing.serverID isEqual:record.serverID] ||
                   fabs(existing.createdAt - record.createdAt) > 0.5 ||
                   (record.recalled && fabs(existing.recalledAt - record.recalledAt) > 0.5);
    if (!changed) {
        state.record = existing;
        state.recalled = existing.recalled;
        return;
    }

    DYYYRecallRecord *saved = [store saveRecord:record];
    state.record = saved;
    state.recalled = saved.recalled;
    if (saved.available && saved.content.count > 0) {
        state.capturedContent = saved.content;
    }
    BOOL becameRecalled = saved.recalled && !(existing && existing.recalled);
    BOOL availabilityChanged = saved.available != (existing && existing.available);
    if (becameRecalled || (saved.recalled && availabilityChanged)) {
        DYYYRecallScheduleChangeNotification();
    }
}

#pragma mark - Message hooks

static void DYYYRecallPushFrame(id message, DYYYRecallOperation operation, DYYYRecallFrame *frame) {
    frame->object = (__bridge const void *)message;
    frame->operation = operation;
    frame->previous = DYYYRecallFrameTop;
    DYYYRecallFrameTop = frame;
}

static void DYYYRecallPopFrame(DYYYRecallFrame *frame) {
    DYYYRecallFrameTop = frame->previous;
}

static id DYYYRecallContentGetter(id message, SEL selector) {
    DYYYRecallMessageState *state = DYYYRecallStateForMessage(message, NO);
    BOOL nested = DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationReadContent) ||
                  DYYYRecallFrameIsMutating((__bridge const void *)message);
    if (!nested && state && DYYYRecallIsEnabled() && state.recalled && !state.outgoing &&
        state.record.available && state.record.content.count > 0) {
        return state.record.content;
    }
    if (nested) {
        return DYYYRecallOriginalContent(message, selector);
    }
    DYYYRecallFrame frame;
    DYYYRecallPushFrame(message, DYYYRecallOperationReadContent, &frame);
    id result = nil;
    @try {
        result = DYYYRecallOriginalContent(message, selector);
    } @finally {
        DYYYRecallPopFrame(&frame);
    }
    return result;
}

static BOOL DYYYRecallRecalledGetter(id message, SEL selector) {
    DYYYRecallMessageState *state = DYYYRecallStateForMessage(message, NO);
    BOOL nested = DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationReadRecalled) ||
                  DYYYRecallFrameIsMutating((__bridge const void *)message);
    if (!nested && state && DYYYRecallIsEnabled() && state.recalled && !state.outgoing &&
        state.record.available && state.record.content.count > 0) {
        return NO;
    }
    if (nested) {
        return DYYYRecallOriginalRecalled(message, selector);
    }
    DYYYRecallFrame frame;
    DYYYRecallPushFrame(message, DYYYRecallOperationReadRecalled, &frame);
    BOOL result = NO;
    @try {
        result = DYYYRecallOriginalRecalled(message, selector);
    } @finally {
        DYYYRecallPopFrame(&frame);
    }
    return result;
}

static void DYYYRecallSetContentHook(id message, SEL selector, id content) {
    if (DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationWriteContent)) {
        DYYYRecallOriginalSetContent(message, selector, content);
        return;
    }
    BOOL deferred = DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationApply) ||
                    DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationApplyV2);
    DYYYRecallFrame frame;
    DYYYRecallPushFrame(message, DYYYRecallOperationWriteContent, &frame);
    @try {
        DYYYRecallMessageState *state = DYYYRecallStateForMessage(message, DYYYRecallIsEnabled());
        if (state) {
            if (DYYYRecallContentAvailable(content)) {
                NSDictionary *safeContent = DYYYRecallJSONSafeDictionary(content);
                if (safeContent) {
                    state.capturedContent = safeContent;
                }
            } else if (DYYYRecallIsHidedContent(content)) {
                state.recalled = YES;
            }
        }
        DYYYRecallOriginalSetContent(message, selector, content);
    } @finally {
        DYYYRecallPopFrame(&frame);
    }
    if (!deferred) {
        DYYYRecallObserveMessage(message);
    }
}

static void DYYYRecallSetRecalledHook(id message, SEL selector, BOOL recalled) {
    if (DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationWriteRecalled)) {
        DYYYRecallOriginalSetRecalled(message, selector, recalled);
        return;
    }
    BOOL deferred = DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationApply) ||
                    DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationApplyV2);
    DYYYRecallFrame frame;
    DYYYRecallPushFrame(message, DYYYRecallOperationWriteRecalled, &frame);
    @try {
        DYYYRecallMessageState *state = DYYYRecallStateForMessage(message, DYYYRecallIsEnabled());
        if (state) {
            state.rawRecalled = recalled;
            if (recalled) {
                state.recalled = YES;
            }
        }
        DYYYRecallOriginalSetRecalled(message, selector, recalled);
    } @finally {
        DYYYRecallPopFrame(&frame);
    }
    if (!deferred) {
        DYYYRecallObserveMessage(message);
    }
}

static void DYYYRecallSetRecalledContentHook(id message, SEL selector, id content) {
    if (DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationWriteRecalledContent)) {
        DYYYRecallOriginalSetRecalledContent(message, selector, content);
        return;
    }
    BOOL deferred = DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationApply) ||
                    DYYYRecallFrameContains((__bridge const void *)message, DYYYRecallOperationApplyV2);
    DYYYRecallFrame frame;
    DYYYRecallPushFrame(message, DYYYRecallOperationWriteRecalledContent, &frame);
    @try {
        DYYYRecallMessageState *state = DYYYRecallStateForMessage(message, DYYYRecallIsEnabled());
        if (state && DYYYRecallContentAvailable(content)) {
            NSDictionary *safeContent = DYYYRecallJSONSafeDictionary(content);
            if (safeContent) {
                state.capturedContent = safeContent;
            }
            state.recalled = YES;
        }
        DYYYRecallOriginalSetRecalledContent(message, selector, content);
    } @finally {
        DYYYRecallPopFrame(&frame);
    }
    if (!deferred) {
        DYYYRecallObserveMessage(message);
    }
}

static void DYYYRecallApplyMessageHook(id message, SEL selector, id model, DYYYRecallOperation operation,
                                       void (*original)(id, SEL, id)) {
    if (DYYYRecallFrameContains((__bridge const void *)message, operation)) {
        original(message, selector, model);
        return;
    }
    DYYYRecallFrame frame;
    DYYYRecallPushFrame(message, operation, &frame);
    @try {
        original(message, selector, model);
    } @finally {
        DYYYRecallPopFrame(&frame);
    }
    DYYYRecallObserveMessage(message);
}

static void DYYYRecallApplyHook(id message, SEL selector, id model) {
    DYYYRecallApplyMessageHook(message, selector, model, DYYYRecallOperationApply, DYYYRecallOriginalApply);
}

static void DYYYRecallApplyV2Hook(id message, SEL selector, id model) {
    DYYYRecallApplyMessageHook(message, selector, model, DYYYRecallOperationApplyV2, DYYYRecallOriginalApplyV2);
}

#pragma mark - Runtime hook installation

static BOOL DYYYRecallTypeMatches(char actual, char expected) {
    if (actual == expected) {
        return YES;
    }
    if (expected == 'B' || expected == 'c') {
        return actual == 'B' || actual == 'c';
    }
    return NO;
}

static BOOL DYYYRecallMethodCompatible(Class cls, SEL selector, char resultType, NSUInteger argumentCount,
                                       const char *argumentTypes, IMP *outPrevious) {
    if (!cls || !selector) {
        return NO;
    }
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != argumentCount) {
        return NO;
    }
    char returnBuffer[16] = {0};
    method_getReturnType(method, returnBuffer, sizeof(returnBuffer));
    if (!DYYYRecallTypeMatches(returnBuffer[0], resultType)) {
        return NO;
    }
    for (NSUInteger index = 2; index < argumentCount; index++) {
        char argumentBuffer[16] = {0};
        method_getArgumentType(method, (unsigned int)index, argumentBuffer, sizeof(argumentBuffer));
        if (!DYYYRecallTypeMatches(argumentBuffer[0], argumentTypes[index - 2])) {
            return NO;
        }
    }
    if (outPrevious) {
        *outPrevious = method_getImplementation(method);
    }
    return YES;
}

static BOOL DYYYRecallApplyHookReplacement(Class cls, SEL selector, IMP replacement) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) {
        return NO;
    }
    if (method_getImplementation(method) == replacement) {
        return YES;
    }
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        Method current = class_getInstanceMethod(cls, selector);
        if (!current) {
            return NO;
        }
        method_setImplementation(current, replacement);
    }
    return YES;
}

static BOOL DYYYRecallInstallInstanceHook(Class cls, SEL selector, IMP replacement, IMP *originalSlot,
                                          char resultType, NSUInteger argumentCount, const char *argumentTypes) {
    if (*originalSlot) {
        return YES;
    }
    IMP previous = NULL;
    if (!DYYYRecallMethodCompatible(cls, selector, resultType, argumentCount, argumentTypes, &previous)) {
        return NO;
    }
    if (previous == replacement) {
        *originalSlot = previous;
        return YES;
    }
    if (!DYYYRecallApplyHookReplacement(cls, selector, replacement)) {
        return NO;
    }
    *originalSlot = previous;
    return YES;
}

static NSUInteger DYYYRecallInstallMessageHooks(void) {
    Class cls = NSClassFromString(@"TIMXOMessage");
    if (!cls) {
        return 0;
    }
    NSUInteger added = 0;
    if (!DYYYRecallOriginalContent &&
        DYYYRecallInstallInstanceHook(cls, @selector(content), (IMP)DYYYRecallContentGetter,
                                      (IMP *)&DYYYRecallOriginalContent, '@', 2, "")) {
        added++;
    }
    if (!DYYYRecallOriginalSetContent &&
        DYYYRecallInstallInstanceHook(cls, @selector(setContent:), (IMP)DYYYRecallSetContentHook,
                                      (IMP *)&DYYYRecallOriginalSetContent, 'v', 3, "@")) {
        added++;
    }
    if (!DYYYRecallOriginalRecalled &&
        DYYYRecallInstallInstanceHook(cls, @selector(recalled), (IMP)DYYYRecallRecalledGetter,
                                      (IMP *)&DYYYRecallOriginalRecalled, 'B', 2, "")) {
        added++;
    }
    if (!DYYYRecallOriginalSetRecalled &&
        DYYYRecallInstallInstanceHook(cls, @selector(setRecalled:), (IMP)DYYYRecallSetRecalledHook,
                                      (IMP *)&DYYYRecallOriginalSetRecalled, 'v', 3, "B")) {
        added++;
    }
    if (!DYYYRecallOriginalSetRecalledContent &&
        DYYYRecallInstallInstanceHook(cls, @selector(setRecalledContent:), (IMP)DYYYRecallSetRecalledContentHook,
                                      (IMP *)&DYYYRecallOriginalSetRecalledContent, 'v', 3, "@")) {
        added++;
    }
    if (!DYYYRecallOriginalApply &&
        DYYYRecallInstallInstanceHook(cls, @selector(applyAttributesFromModel:), (IMP)DYYYRecallApplyHook,
                                      (IMP *)&DYYYRecallOriginalApply, 'v', 3, "@")) {
        added++;
    }
    if (!DYYYRecallOriginalApplyV2 &&
        DYYYRecallInstallInstanceHook(cls, @selector(applyAttributesFromModelV2:), (IMP)DYYYRecallApplyV2Hook,
                                      (IMP *)&DYYYRecallOriginalApplyV2, 'v', 3, "@")) {
        added++;
    }
    return added;
}

#pragma mark - Cell badge

@interface DYYYRecallCellState : NSObject
@property(nonatomic, strong) UILabel *badge;
@property(nonatomic) BOOL updateScheduled;
@property(nonatomic) BOOL updating;
@property(nonatomic) BOOL active;
@end

@implementation DYYYRecallCellState
@end

static char kDYYYRecallCellStateKey;
static NSHashTable *DYYYRecallControllers(void);
static void DYYYRecallUpdateCellBadge(UITableViewCell *cell);
static void DYYYRecallScheduleCellUpdate(UITableViewCell *cell);

static DYYYRecallCellState *DYYYRecallCellStateForCell(UITableViewCell *cell, BOOL create) {
    if (!cell) {
        return nil;
    }
    DYYYRecallCellState *state = objc_getAssociatedObject(cell, &kDYYYRecallCellStateKey);
    if (!state && create) {
        @synchronized (cell) {
            state = objc_getAssociatedObject(cell, &kDYYYRecallCellStateKey);
            if (!state) {
                state = [DYYYRecallCellState new];
                objc_setAssociatedObject(cell, &kDYYYRecallCellStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
    return state;
}

static id DYYYRecallMessageForCell(UITableViewCell *cell) {
    id context = DYYYRecallRead(cell, @"currentContext");
    id viewModel = DYYYRecallRead(context, @"messageViewModel") ?: DYYYRecallRead(cell, @"viewModel");
    id message = DYYYRecallRead(viewModel, @"iesMessage") ?: DYYYRecallRead(viewModel, @"message");
    if (!message) {
        message = DYYYRecallRead(cell, @"message");
    }
    return message;
}

static BOOL DYYYRecallRectValid(CGRect rect) {
    return !CGRectIsNull(rect) && !CGRectIsInfinite(rect) &&
           isfinite(rect.origin.x + rect.origin.y + rect.size.width + rect.size.height) &&
           rect.size.width > 8 && rect.size.height > 8;
}

static BOOL DYYYRecallViewVisibleInCell(UIView *view, UITableViewCell *cell) {
    if (![view isKindOfClass:UIView.class] || view.hidden || view.alpha < 0.01) {
        return NO;
    }
    if ([view.accessibilityIdentifier isEqualToString:@"DYYY.RecallBadge"]) {
        return NO;
    }
    NSString *name = NSStringFromClass(view.class);
    for (NSString *exclude in @[ @"Avatar", @"Nickname", @"NameLabel", @"State", @"ReplyButton", @"QuickReply", @"Header", @"Footer" ]) {
        if ([name containsString:exclude]) {
            return NO;
        }
    }
    UIView *ancestor = view;
    for (NSUInteger depth = 0; ancestor && depth < 20; depth++, ancestor = ancestor.superview) {
        if (ancestor.hidden || ancestor.alpha < 0.01) {
            return NO;
        }
        if (ancestor == cell) {
            return YES;
        }
    }
    return NO;
}

static NSInteger DYYYRecallBubbleScore(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    if ([name isEqualToString:@"AWEIMMessageBubbleGradientView"]) {
        return 150;
    }
    if ([name isEqualToString:@"AWEIMShapeView"]) {
        return 120;
    }
    if ([name hasPrefix:@"AWEIM"] && [name containsString:@"Bubble"] && ![name containsString:@"Window"]) {
        return 100;
    }
    if ([name hasPrefix:@"AWEIM"] &&
        ([name containsString:@"ImageContentView"] || [name containsString:@"VideoContentView"] ||
         [name containsString:@"AudioContentView"])) {
        return 95;
    }
    if ([name hasPrefix:@"AWEIM"] && [name containsString:@"CardView"]) {
        return 105;
    }
    if ([name hasPrefix:@"AWEIM"] && [name hasSuffix:@"ContentView"] &&
        ([name containsString:@"Share"] || [name containsString:@"Feed"] || [name containsString:@"Aweme"] ||
         [name containsString:@"Lynx"] || [name containsString:@"BigPicture"] || [name containsString:@"LinkPreview"])) {
        return 105;
    }
    if ([name hasPrefix:@"AWEIM"] && ([name containsString:@"TextContent"] || [name containsString:@"RichText"])) {
        return 80;
    }
    return 0;
}

static UIView *DYYYRecallActualBubbleView(UIView *view, UITableViewCell *cell) {
    if (![view isKindOfClass:UIView.class]) {
        return nil;
    }
    NSString *name = NSStringFromClass(view.class);
    if ([name isEqualToString:@"AWEIMMessageBubbleGradientView"]) {
        for (NSString *key in @[ @"userBubbleView", @"gradientView" ]) {
            UIView *inner = DYYYRecallRead(view, key);
            if ([inner isKindOfClass:UIView.class] && [inner isDescendantOfView:view] &&
                DYYYRecallViewVisibleInCell(inner, cell)) {
                if (![inner isKindOfClass:UIImageView.class] || ((UIImageView *)inner).image) {
                    return inner;
                }
            }
        }
    }
    return DYYYRecallViewVisibleInCell(view, cell) ? view : nil;
}

static UIView *DYYYRecallFindBubbleInView(UIView *view, UITableViewCell *cell, NSUInteger depth, NSUInteger *budget,
                                          NSInteger *bestScore) {
    if (!view || depth > 8 || *budget == 0 || view.hidden || view.alpha < 0.01) {
        return nil;
    }
    (*budget)--;
    UIView *best = nil;
    NSInteger score = DYYYRecallBubbleScore(view);
    if (score > *bestScore) {
        UIView *actual = DYYYRecallActualBubbleView(view, cell);
        if (actual) {
            CGRect rect = [actual convertRect:actual.bounds toView:cell.contentView];
            CGRect bounds = cell.contentView.bounds;
            if (DYYYRecallRectValid(rect) && rect.size.width <= bounds.size.width - 12 &&
                CGRectIntersectsRect(rect, bounds)) {
                *bestScore = score;
                best = actual;
            }
        }
    }
    for (UIView *child in view.subviews) {
        UIView *candidate = DYYYRecallFindBubbleInView(child, cell, depth + 1, budget, bestScore);
        if (candidate) {
            best = candidate;
        }
    }
    return best;
}

static CGRect DYYYRecallBubbleRect(UITableViewCell *cell) {
    UIView *best = nil;
    NSInteger bestScore = 0;
    for (NSString *key in @[ @"bubbleView", @"visibleContentView", @"contentTargetView" ]) {
        UIView *candidate = DYYYRecallRead(cell, key);
        if (![candidate isKindOfClass:UIView.class]) {
            continue;
        }
        UIView *actual = DYYYRecallActualBubbleView(candidate, cell);
        if (!actual) {
            continue;
        }
        NSInteger score = DYYYRecallBubbleScore(actual) + 10;
        if (score > bestScore) {
            best = actual;
            bestScore = score;
        }
    }
    NSUInteger budget = 220;
    UIView *found = DYYYRecallFindBubbleInView(cell.contentView, cell, 0, &budget, &bestScore);
    if (found) {
        best = found;
    }
    if (!best) {
        return CGRectNull;
    }
    return [best convertRect:best.bounds toView:cell.contentView];
}

static void DYYYRecallConfigureBadge(UILabel *badge, BOOL available) {
    UIFont *font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
        scaledFontForFont:[UIFont systemFontOfSize:11 weight:UIFontWeightSemibold]
          maximumPointSize:18];
    badge.font = font;
    badge.text = DYYYRecallBadgeText();
    badge.textAlignment = NSTextAlignmentCenter;
    badge.lineBreakMode = NSLineBreakByTruncatingTail;
    UIColor *accent = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      return traits.userInterfaceStyle == UIUserInterfaceStyleDark
                 ? [UIColor colorWithRed:.86 green:.64 blue:.69 alpha:1]
                 : [UIColor colorWithRed:.51 green:.28 blue:.34 alpha:1];
    }];
    badge.textColor = accent;
    badge.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
      return traits.userInterfaceStyle == UIUserInterfaceStyleDark
                 ? [UIColor colorWithRed:.20 green:.16 blue:.18 alpha:.9]
                 : [UIColor colorWithRed:.97 green:.93 blue:.94 alpha:.94];
    }];
    badge.layer.borderColor = [[accent colorWithAlphaComponent:.27] resolvedColorWithTraitCollection:badge.traitCollection].CGColor;
    badge.accessibilityLabel = available ? @"对方已撤回，原始内容已保留" : @"对方已撤回，原文未取得";
}

static UILabel *DYYYRecallBadgeForCell(UITableViewCell *cell, BOOL create) {
    DYYYRecallCellState *state = DYYYRecallCellStateForCell(cell, create);
    if (!state) {
        return nil;
    }
    if (!state.badge && create) {
        UILabel *badge = [UILabel new];
        badge.userInteractionEnabled = NO;
        badge.isAccessibilityElement = YES;
        badge.accessibilityIdentifier = @"DYYY.RecallBadge";
        badge.layer.cornerRadius = 7;
        badge.layer.masksToBounds = YES;
        badge.layer.borderWidth = 0.5;
        badge.hidden = YES;
        [cell.contentView addSubview:badge];
        state.badge = badge;
    } else if (state.badge && state.badge.superview != cell.contentView) {
        // 复用或 cell 重建子视图后确保标记仍挂在 contentView 上。
        [cell.contentView addSubview:state.badge];
    }
    return state.badge;
}

static void DYYYRecallUpdateCellBadge(UITableViewCell *cell) {
    if (![cell isKindOfClass:UITableViewCell.class]) {
        return;
    }
    if (!NSThread.isMainThread) {
        __weak UITableViewCell *weakCell = cell;
        dispatch_async(dispatch_get_main_queue(), ^{
          UITableViewCell *strongCell = weakCell;
          if (strongCell) {
              DYYYRecallUpdateCellBadge(strongCell);
          }
        });
        return;
    }
    DYYYRecallCellState *cellState = DYYYRecallCellStateForCell(cell, YES);
    if (!cellState || cellState.updating) {
        return;
    }
    cellState.updating = YES;
    @try {
        UILabel *badge = cellState.badge;
        if (!DYYYRecallIsEnabled() || !DYYYRecallBadgeEnabled()) {
            badge.hidden = YES;
            cellState.active = NO;
            return;
        }
        id message = DYYYRecallMessageForCell(cell);
        if (!message) {
            badge.hidden = YES;
            cellState.active = NO;
            return;
        }
        DYYYRecallObserveMessage(message);
        DYYYRecallMessageState *state = DYYYRecallStateForMessage(message, NO);
        if (!state || state.outgoing || !state.recalled) {
            badge.hidden = YES;
            cellState.active = NO;
            return;
        }
        badge = DYYYRecallBadgeForCell(cell, YES);
        BOOL available = state.record.available && state.record.content.count > 0;
        DYYYRecallConfigureBadge(badge, available);
        CGSize textSize = [badge.text sizeWithAttributes:@{NSFontAttributeName: badge.font}];
        CGFloat width = MIN(156.0, ceil(textSize.width) + 14.0);
        CGFloat height = ceil(badge.font.lineHeight) + 6.0;
        CGRect bounds = cell.contentView.bounds;
        if (bounds.size.width <= 0 || bounds.size.height <= 0) {
            bounds = cell.bounds;
        }
        CGRect bubble = DYYYRecallBubbleRect(cell);
        CGRect frame;
        if (!CGRectIsNull(bubble) && !CGRectIsEmpty(bubble)) {
            CGFloat rightSpace = CGRectGetMaxX(bounds) - CGRectGetMaxX(bubble) - 4.0;
            if (rightSpace >= width + 4.0) {
                frame = CGRectMake(CGRectGetMaxX(bubble) + 4.0, CGRectGetMidY(bubble) - height / 2.0, width, height);
            } else if (CGRectGetMinY(bubble) - height - 2.0 >= 2.0) {
                frame = CGRectMake(MAX(4.0, CGRectGetMinX(bubble)), CGRectGetMinY(bubble) - height - 2.0, width, height);
            } else if (CGRectGetMaxY(bubble) + height + 2.0 <= CGRectGetMaxY(bounds) - 2.0) {
                frame = CGRectMake(MAX(4.0, CGRectGetMinX(bubble)), CGRectGetMaxY(bubble) + 2.0, width, height);
            } else {
                CGFloat y = MAX(2.0, MIN(CGRectGetMaxY(bounds) - height - 2.0, CGRectGetMidY(bubble) - height / 2.0));
                frame = CGRectMake(MAX(4.0, CGRectGetMaxX(bounds) - width - 6.0), y, width, height);
            }
        } else {
            frame = CGRectMake(MAX(4.0, CGRectGetMaxX(bounds) - width - 6.0),
                               MAX(2.0, (CGRectGetHeight(bounds) - height) / 2.0), width, height);
        }
        badge.hidden = NO;
        badge.frame = CGRectIntegral(frame);
        [cell.contentView bringSubviewToFront:badge];
        cellState.active = YES;
    } @finally {
        cellState.updating = NO;
    }
}

static void DYYYRecallScheduleCellUpdate(UITableViewCell *cell) {
    if (![cell isKindOfClass:UITableViewCell.class]) {
        return;
    }
    if (!NSThread.isMainThread) {
        __weak UITableViewCell *weakCell = cell;
        dispatch_async(dispatch_get_main_queue(), ^{
          UITableViewCell *strongCell = weakCell;
          if (strongCell) {
              DYYYRecallScheduleCellUpdate(strongCell);
          }
        });
        return;
    }
    DYYYRecallCellState *state = DYYYRecallCellStateForCell(cell, YES);
    if (!state || state.updateScheduled) {
        return;
    }
    state.updateScheduled = YES;
    __weak UITableViewCell *weakCell = cell;
    dispatch_async(dispatch_get_main_queue(), ^{
      UITableViewCell *strongCell = weakCell;
      if (!strongCell) {
          return;
      }
      DYYYRecallCellState *current = DYYYRecallCellStateForCell(strongCell, NO);
      if (current) {
          current.updateScheduled = NO;
      }
      DYYYRecallUpdateCellBadge(strongCell);
    });
}

#pragma mark - View controller / cell hooks

static NSHashTable *DYYYRecallControllers(void) {
    static NSHashTable *controllers = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      controllers = [NSHashTable weakObjectsHashTable];
    });
    return controllers;
}

static void DYYYRecallRegisterController(id controller) {
    if (![controller isKindOfClass:UIViewController.class] || !NSThread.isMainThread) {
        return;
    }
    [DYYYRecallControllers() addObject:controller];
}

static void DYYYRecallRefreshVisibleCells(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
          DYYYRecallRefreshVisibleCells();
        });
        return;
    }
    for (id object in DYYYRecallControllers().allObjects) {
        if (![object isKindOfClass:UIViewController.class]) {
            continue;
        }
        UIViewController *controller = object;
        if (!controller.isViewLoaded || !controller.view.window) {
            continue;
        }
        id tableView = DYYYRecallRead(controller, @"tableView");
        if (![tableView isKindOfClass:UITableView.class]) {
            continue;
        }
        for (UITableViewCell *cell in [(UITableView *)tableView visibleCells]) {
            if ([cell isKindOfClass:UITableViewCell.class]) {
                DYYYRecallScheduleCellUpdate(cell);
            }
        }
    }
}

@interface DYYYRecallIMPHolder : NSObject
@property(nonatomic) IMP imp;
@end

@implementation DYYYRecallIMPHolder
@end

static NSMutableSet<NSString *> *DYYYRecallInstalledUIHooks(void) {
    static NSMutableSet<NSString *> *hooks = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      hooks = [NSMutableSet set];
    });
    return hooks;
}

static void DYYYRecallInstallCellClassHooks(NSString *className) {
    Class cls = NSClassFromString(className);
    if (!cls) {
        return;
    }

    NSString *layoutKey = [className stringByAppendingString:@":layoutSubviews"];
    if (![DYYYRecallInstalledUIHooks() containsObject:layoutKey]) {
        SEL selector = @selector(layoutSubviews);
        IMP previous = NULL;
        if (DYYYRecallMethodCompatible(cls, selector, 'v', 2, "", &previous)) {
            DYYYRecallIMPHolder *holder = [DYYYRecallIMPHolder new];
            holder.imp = previous;
            IMP replacement = imp_implementationWithBlock(^(UITableViewCell *cell) {
              if (holder.imp) {
                  ((void (*)(id, SEL))holder.imp)(cell, selector);
              }
              DYYYRecallCellState *state = DYYYRecallCellStateForCell(cell, NO);
              if (state && state.active) {
                  DYYYRecallScheduleCellUpdate(cell);
              }
            });
            if (DYYYRecallApplyHookReplacement(cls, selector, replacement)) {
                [DYYYRecallInstalledUIHooks() addObject:layoutKey];
            } else {
                imp_removeBlock(replacement);
            }
        }
    }

    NSString *reuseKey = [className stringByAppendingString:@":prepareForReuse"];
    if (![DYYYRecallInstalledUIHooks() containsObject:reuseKey]) {
        SEL selector = @selector(prepareForReuse);
        IMP previous = NULL;
        if (DYYYRecallMethodCompatible(cls, selector, 'v', 2, "", &previous)) {
            DYYYRecallIMPHolder *holder = [DYYYRecallIMPHolder new];
            holder.imp = previous;
            IMP replacement = imp_implementationWithBlock(^(UITableViewCell *cell) {
              if (holder.imp) {
                  ((void (*)(id, SEL))holder.imp)(cell, selector);
              }
              DYYYRecallCellState *state = DYYYRecallCellStateForCell(cell, NO);
              if (state) {
                  state.badge.hidden = YES;
                  state.active = NO;
              }
            });
            if (DYYYRecallApplyHookReplacement(cls, selector, replacement)) {
                [DYYYRecallInstalledUIHooks() addObject:reuseKey];
            } else {
                imp_removeBlock(replacement);
            }
        }
    }
}

static NSUInteger DYYYRecallInstallUIHooks(void) {
    if (!NSThread.isMainThread) {
        return 0;
    }
    NSUInteger added = 0;
    NSString *willDisplayKey = @"AWEIMMessageListViewController:willDisplayCell";
    if (![DYYYRecallInstalledUIHooks() containsObject:willDisplayKey]) {
        Class cls = NSClassFromString(@"AWEIMMessageListViewController");
        SEL selector = NSSelectorFromString(@"tableView:willDisplayCell:forRowAtIndexPath:");
        IMP previous = NULL;
        if (DYYYRecallMethodCompatible(cls, selector, 'v', 5, "@@@", &previous)) {
            DYYYRecallIMPHolder *holder = [DYYYRecallIMPHolder new];
            holder.imp = previous;
            IMP replacement = imp_implementationWithBlock(^(id controller, id aTableView, id cell, id indexPath) {
              if (holder.imp) {
                  ((void (*)(id, SEL, id, id, id))holder.imp)(controller, selector, aTableView, cell, indexPath);
              }
              if ([cell isKindOfClass:UITableViewCell.class]) {
                  if (!DYYYRecallOriginalContent) {
                      DYYYRecallInstallMessageHooks();
                  }
                  DYYYRecallRegisterController(controller);
                  DYYYRecallScheduleCellUpdate(cell);
              }
            });
            if (DYYYRecallApplyHookReplacement(cls, selector, replacement)) {
                [DYYYRecallInstalledUIHooks() addObject:willDisplayKey];
                added++;
            } else {
                imp_removeBlock(replacement);
            }
        }
    }
    NSArray<NSString *> *cellClasses = @[
        @"AWEIMReusableCommonCell", @"AWEIMMessageBaseTableViewCell", @"AWEIMUserMessageTableViewCell",
        @"AWEIMTextLinkMessageTableViewCell", @"AWEIMThirdPartLinkMessageTableViewCell",
        @"AWEIMShareH5GoodsMessageTableViewCell", @"AWEIMShareGameMessageTableViewCell",
        @"AWEIMShareLiveMessageTableViewCell", @"AWEIMVoipMessageTableViewCell",
        @"AWEIMCloseFriendInviteMessageTableViewCell", @"AWEIMInviteFriendTableViewCell",
    ];
    for (NSString *className in cellClasses) {
        NSUInteger before = DYYYRecallInstalledUIHooks().count;
        DYYYRecallInstallCellClassHooks(className);
        if (DYYYRecallInstalledUIHooks().count > before) {
            added++;
        }
    }
    return added;
}

static void DYYYRecallInstallAllHooks(void) {
    if (!NSThread.isMainThread) {
        return;
    }
    DYYYRecallEnsureDefaults();
    NSUInteger added = DYYYRecallInstallMessageHooks();
    added += DYYYRecallInstallUIHooks();
    if (added > 0) {
        NSLog(@"[DYYY][消息防撤回] Installed %lu hooks", (unsigned long)added);
    }
}

void DYYYRecallStart(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      dispatch_async(dispatch_get_main_queue(), ^{
        DYYYRecallInstallAllHooks();
        for (NSNumber *delay in @[ @1, @3, @10 ]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                             DYYYRecallInstallAllHooks();
                           });
        }
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:DYYYRecallDidChangeNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *notification) {
                          DYYYRecallRefreshVisibleCells();
                        }];
        [center addObserverForName:NSUserDefaultsDidChangeNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *notification) {
                          DYYYRecallRefreshVisibleCells();
                        }];
        [center addObserverForName:UIContentSizeCategoryDidChangeNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *notification) {
                          DYYYRecallRefreshVisibleCells();
                        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *notification) {
                          DYYYRecallInstallAllHooks();
                          DYYYRecallRefreshVisibleCells();
                        }];
      });
    });
}
