#import "DYYYConfirmCore.h"
#import "DYYYConfirmHooks.h"

#import "DYYYConfirmPrompt.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <stdatomic.h>
#import <string.h>

typedef NS_ENUM(NSUInteger, DYYYConfirmShape) {
    DYYYConfirmShapeV, DYYYConfirmShapeO, DYYYConfirmShapeOO, DYYYConfirmShapeOOO, DYYYConfirmShapeOOOO, DYYYConfirmShapeOOOOO, DYYYConfirmShapeOOOOOOO,
    DYYYConfirmShapeB, DYYYConfirmShapeQ, DYYYConfirmShapeS, DYYYConfirmShapeP, DYYYConfirmShapeBO, DYYYConfirmShapeBOBO, DYYYConfirmShapeOOBO,
    DYYYConfirmShapeOBO, DYYYConfirmShapeOOQO, DYYYConfirmShapeOQQO, DYYYConfirmShapeF7, DYYYConfirmShapeF9, DYYYConfirmShapeF11,
    DYYYConfirmShapeOOOIOO, DYYYConfirmShapeOOOIBOO, DYYYConfirmShapeOOOIOOOO, DYYYConfirmShapeOOOOOIBOOO
};
typedef struct {
    const char *className;
    const char *selectorName;
    DYYYConfirmShape shape;
    DYYYConfirmActionType action;
    DYYYConfirmIntent intent;
    NSInteger subject;
    NSInteger completion;
} DYYYConfirmHook;

static const DYYYConfirmHook DYYYConfirmHooks[] = {
#define DYYYConfirm_HOOK(cls, sel, shape, action, intent, subject, completion) \
    {cls, sel, DYYYConfirmShape##shape, DYYYConfirmAction##action, DYYYConfirmIntent##intent, subject, completion},
#include "DYYYConfirmHookList.h"
#undef DYYYConfirm_HOOK
};

static const char *DYYYConfirmShapeTypes(DYYYConfirmShape shape) {
    switch (shape) {
        case DYYYConfirmShapeV: return "";
        case DYYYConfirmShapeO: return "@";
        case DYYYConfirmShapeOO: return "@@";
        case DYYYConfirmShapeOOO: return "@@@";
        case DYYYConfirmShapeOOOO: return "@@@@";
        case DYYYConfirmShapeOOOOO: return "@@@@@";
        case DYYYConfirmShapeOOOOOOO: return "@@@@@@@";
        case DYYYConfirmShapeB: return "B";
        case DYYYConfirmShapeQ: return "Q";
        case DYYYConfirmShapeS: return "q";
        case DYYYConfirmShapeP: return "P";
        case DYYYConfirmShapeBO: return "B@";
        case DYYYConfirmShapeBOBO: return "B@B@";
        case DYYYConfirmShapeOOBO: return "@@B@";
        case DYYYConfirmShapeOBO: return "@B@";
        case DYYYConfirmShapeOOQO: return "@@Q@";
        case DYYYConfirmShapeOQQO: return "@QQ@";
        case DYYYConfirmShapeF7: return "@@@@@@d";
        case DYYYConfirmShapeF9: return "@@@@@@dB@";
        case DYYYConfirmShapeF11: return "@@@@@@@dB@B";
        case DYYYConfirmShapeOOOIOO: return "@@@i@@";
        case DYYYConfirmShapeOOOIBOO: return "@@@iB@@";
        case DYYYConfirmShapeOOOIOOOO: return "@@@i@@@@";
        case DYYYConfirmShapeOOOOOIBOOO: return "@@@@@iB@@@";
    }
    return NULL;
}
static BOOL DYYYConfirmMatches(Method method, DYYYConfirmShape shape) {
    if (!method) return NO;
    const char *types = DYYYConfirmShapeTypes(shape);
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (!types || signature.methodReturnType[0] != 'v' || signature.numberOfArguments != strlen(types) + 2) return NO;
    for (NSUInteger i = 0; types[i]; i++) {
        const char *actual = [signature getArgumentTypeAtIndex:i + 2];
        if (types[i] == 'P') {
            if (strcmp(actual, @encode(CGPoint)) != 0) return NO;
        } else if (actual[0] != types[i]) return NO;
    }
    return YES;
}

static BOOL DYYYConfirmIsBlock(id object) {
    Class cls = NSClassFromString(@"NSBlock");
    return cls && [object isKindOfClass:cls];
}

static id DYYYConfirmBox(id object) {
    return DYYYConfirmIsBlock(object) ? [object copy] : object ?: NSNull.null;
}
static id DYYYConfirmArg(NSArray *arguments, NSInteger index) {
    if (index < 0 || index >= (NSInteger)arguments.count) return nil;
    return arguments[index] == NSNull.null ? nil : arguments[index];
}

struct DYYYConfirmBlockLayout {
    void *isa;
    int flags;
    int reserved;
    void (*invoke)(void *, ...);
    void *descriptor;
};
static NSMethodSignature *DYYYConfirmBlockSignature(id block) {
    if (!DYYYConfirmIsBlock(block)) return nil;
    struct DYYYConfirmBlockLayout *layout = (__bridge void *)block;
    if (!(layout->flags & (1 << 30))) return nil;
    uint8_t *descriptor = (uint8_t *)layout->descriptor + 2 * sizeof(unsigned long);
    if (layout->flags & (1 << 25)) descriptor += 2 * sizeof(void *);
    const char *signature = *(const char **)descriptor;
    return signature ? [NSMethodSignature signatureWithObjCTypes:signature] : nil;
}

static dispatch_block_t DYYYConfirmCancelHandler(id callback, const DYYYConfirmHook *hook, id subject) {
    NSMethodSignature *signature = DYYYConfirmBlockSignature(callback);
    if (!signature || signature.methodReturnType[0] != 'v') return nil;
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled
        userInfo:@{NSLocalizedDescriptionKey: @"已取消本次操作"}];
    if (signature.numberOfArguments == 3 && [signature getArgumentTypeAtIndex:2][0] == '@') {
        if ([signature getArgumentTypeAtIndex:1][0] == '@') {
            return ^{ ((void (^)(id, NSError *))callback)(nil, error); };
        }
        if ([signature getArgumentTypeAtIndex:1][0] == 'B') {
            return ^{ ((void (^)(BOOL, NSError *))callback)(NO, error); };
        }
        if (hook->action == DYYYConfirmActionFollow) {
            NSNumber *status = DYYYConfirmRead(subject, @"followStatus") ?: DYYYConfirmRead(DYYYConfirmRead(subject, @"followInfo"), @"followStatus");
            long long previous = [status isKindOfClass:NSNumber.class] ? status.longLongValue :
                (hook->intent == DYYYConfirmIntentRemove ? 1 : 0);
            switch ([signature getArgumentTypeAtIndex:1][0]) {
                case 'q': return ^{ ((void (^)(long long, NSError *))callback)(previous, error); };
                case 'Q': return ^{ ((void (^)(unsigned long long, NSError *))callback)((unsigned long long)previous, error); };
                case 'i': return ^{ ((void (^)(int, NSError *))callback)((int)previous, error); };
                case 'I': return ^{ ((void (^)(unsigned int, NSError *))callback)((unsigned int)previous, error); };
            }
        }
    }
    return nil;
}

static dispatch_block_t DYYYConfirmUnfollowOperation(const DYYYConfirmHook *hook, id owner, NSArray *arguments) {
    if (hook->action != DYYYConfirmActionFollow || hook->intent == DYYYConfirmIntentAdd) return nil;
    if (strcmp(hook->className, "AWEProfileFollowAreaFollowComponent") == 0 &&
        strcmp(hook->selectorName, "handleFollowEventWithHeaderContext:enterMethod:fromTopButton:completion:") == 0) {
        SEL selector = NSSelectorFromString(@"handleUnfollowEventWithHeaderContext:fromRemoveMate:completion:");
        if (!DYYYConfirmMatches(class_getInstanceMethod([owner class], selector), DYYYConfirmShapeOBO)) return nil;
        id context = DYYYConfirmArg(arguments, 0);
        id completion = DYYYConfirmArg(arguments, 3);
        return ^{
            ((void (*)(id, SEL, id, BOOL, id))objc_msgSend)(owner, selector, context, NO, completion);
        };
    }
    if (strcmp(hook->className, "AWEProfileFollowAreaFollowActionCoordinator") == 0 &&
        strcmp(hook->selectorName, "p_unfollowFromRemoveMate:completion:") == 0) {
        SEL selector = NSSelectorFromString(@"p_startUnfollowFromRemoveMate:completion:");
        if (!DYYYConfirmMatches(class_getInstanceMethod([owner class], selector), DYYYConfirmShapeBO)) return nil;
        BOOL fromRemoveMate = [DYYYConfirmArg(arguments, 0) boolValue];
        id completion = DYYYConfirmArg(arguments, 1);
        return ^{
            ((void (*)(id, SEL, BOOL, id))objc_msgSend)(owner, selector, fromRemoveMate, completion);
        };
    }
    if (strcmp(hook->className, "AWEProfileHeaderFollowAreaCell") == 0 &&
        strcmp(hook->selectorName, "relationBtnClicked:") == 0) {
        id relation = DYYYConfirmRead(owner, @"relationView");
        id machine = DYYYConfirmRead(relation, @"relationBtnStateMachine");
        id state = DYYYConfirmRead(machine, @"currentState");
        id context = DYYYConfirmRead(state, @"context");
        NSString *userID = DYYYConfirmRead(DYYYConfirmRead(DYYYConfirmRead(owner, @"context"), @"userModel"), @"userID");
        if (![userID isKindOfClass:NSString.class] || !userID.length ||
            ![userID isEqual:DYYYConfirmRead(DYYYConfirmRead(DYYYConfirmRead(context, @"followContext"), @"user"), @"userID")]) return nil;
        SEL unfollow = NSSelectorFromString(@"unfollowUser");
        SEL doubleCheck = NSSelectorFromString(@"setEnableDoubleCheckAlert:");
        if (!DYYYConfirmMatches(class_getInstanceMethod([state class], unfollow), DYYYConfirmShapeV) ||
            !DYYYConfirmMatches(class_getInstanceMethod([context class], doubleCheck), DYYYConfirmShapeB)) return nil;
        return ^{
            if (DYYYConfirmRead(owner, @"relationView") != relation || DYYYConfirmRead(machine, @"currentState") != state ||
                DYYYConfirmRead(state, @"context") != context ||
                ![userID isEqual:DYYYConfirmRead(DYYYConfirmRead(DYYYConfirmRead(context, @"followContext"), @"user"), @"userID")]) {
                [DYYYConfirmPrompt showStaleNotice];
                return;
            }
            BOOL originalDoubleCheck = [DYYYConfirmRead(context, @"enableDoubleCheckAlert") boolValue];
            ((void (*)(id, SEL, BOOL))objc_msgSend)(context, doubleCheck, NO);
            @try {
                ((void (*)(id, SEL))objc_msgSend)(state, unfollow);
            } @finally {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(context, doubleCheck, originalDoubleCheck);
            }
        };
    }
    if (strcmp(hook->className, "IESLiveUserCardStore") == 0 &&
        strcmp(hook->selectorName, "actionUnFollow:") == 0) {
        SEL selector = NSSelectorFromString(@"unfollowUser");
        if (!DYYYConfirmMatches(class_getInstanceMethod([owner class], selector), DYYYConfirmShapeV)) return nil;
        return ^{ ((void (*)(id, SEL))objc_msgSend)(owner, selector); };
    }
    if (strcmp(hook->className, "IESLiveUserCardFollowButton") == 0 &&
        strcmp(hook->selectorName, "cancelFollow") == 0) {
        id store = DYYYConfirmRead(owner, @"store");
        SEL selector = NSSelectorFromString(@"unfollowUser");
        if (!DYYYConfirmMatches(class_getInstanceMethod([store class], selector), DYYYConfirmShapeV)) return nil;
        return ^{
            if (DYYYConfirmRead(owner, @"store") != store) {
                [DYYYConfirmPrompt showStaleNotice];
                return;
            }
            ((void (*)(id, SEL))objc_msgSend)(store, selector);
        };
    }
    return nil;
}

static void DYYYConfirmGate(const DYYYConfirmHook *hook, id owner, NSArray *arguments, dispatch_block_t operation) {
    id subject = DYYYConfirmArg(arguments, hook->subject);
    if (!DYYYConfirmEnabled(hook->action)) {
        operation();
        return;
    }
    dispatch_block_t confirmedUnfollow = DYYYConfirmUnfollowOperation(hook, owner, arguments);
    if (DYYYConfirmIsReplaying(hook->action)) {
        DYYYConfirmGuard(hook->action, hook->intent, owner, subject, operation, nil, confirmedUnfollow);
        return;
    }
    id callback = hook->completion == -2 ? DYYYConfirmRead(subject, @"completionBlock") : DYYYConfirmArg(arguments, hook->completion);
    dispatch_block_t cancellation = callback ? DYYYConfirmCancelHandler(callback, hook, subject) : nil;
    if (callback && !cancellation) {
        // 无法构造取消回调时回退原实现，避免用户取消后调用方因收不到 completion 而一直等待。
        NSLog(@"[DYYY][操作确认] Unsupported completion, skip confirmation: %s %s", hook->className, hook->selectorName);
        operation();
        return;
    }
    DYYYConfirmGuard(hook->action, hook->intent, owner, subject, operation, cancellation, confirmedUnfollow);
}

static IMP DYYYConfirmReplacement(const DYYYConfirmHook *hook, SEL selector, IMP original) {
#define ARG(n) DYYYConfirmArg(args, n)
#define GATE(...) DYYYConfirmGate(hook, owner, args, ^{ __VA_ARGS__; })
    switch (hook->shape) {
        case DYYYConfirmShapeV: return imp_implementationWithBlock(^(id owner) {
            NSArray *args = @[];
            GATE(((void (*)(id, SEL))original)(owner, selector));
        });
        case DYYYConfirmShapeO: return imp_implementationWithBlock(^(id owner, id a) {
            NSArray *args = @[DYYYConfirmBox(a)];
            GATE(((void (*)(id, SEL, id))original)(owner, selector, ARG(0)));
        });
        case DYYYConfirmShapeOO: return imp_implementationWithBlock(^(id owner, id a, id b) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b)];
            GATE(((void (*)(id, SEL, id, id))original)(owner, selector, ARG(0), ARG(1)));
        });
        case DYYYConfirmShapeOOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c)];
            GATE(((void (*)(id, SEL, id, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2)));
        });
        case DYYYConfirmShapeOOOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c, id d) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), DYYYConfirmBox(d)];
            GATE(((void (*)(id, SEL, id, id, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), ARG(3)));
        });
        case DYYYConfirmShapeOOOOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c, id d, id e) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), DYYYConfirmBox(d), DYYYConfirmBox(e)];
            GATE(((void (*)(id, SEL, id, id, id, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), ARG(3), ARG(4)));
        });
        case DYYYConfirmShapeOOOOOOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c, id d, id e, id f, id g) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), DYYYConfirmBox(d), DYYYConfirmBox(e), DYYYConfirmBox(f), DYYYConfirmBox(g)];
            GATE(((void (*)(id, SEL, id, id, id, id, id, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), ARG(3), ARG(4), ARG(5), ARG(6)));
        });
        case DYYYConfirmShapeOOOIOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c, int secret, id e, id f) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), @(secret), DYYYConfirmBox(e), DYYYConfirmBox(f)];
            GATE(((void (*)(id, SEL, id, id, id, int, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), secret, ARG(4), ARG(5)));
        });
        case DYYYConfirmShapeOOOIBOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c, int secret, BOOL fifa, id f, id g) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), @(secret), @(fifa), DYYYConfirmBox(f), DYYYConfirmBox(g)];
            GATE(((void (*)(id, SEL, id, id, id, int, BOOL, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), secret, fifa, ARG(5), ARG(6)));
        });
        case DYYYConfirmShapeOOOIOOOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c, int secret, id e, id f, id g, id h) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), @(secret), DYYYConfirmBox(e), DYYYConfirmBox(f), DYYYConfirmBox(g), DYYYConfirmBox(h)];
            GATE(((void (*)(id, SEL, id, id, id, int, id, id, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), secret, ARG(4), ARG(5), ARG(6), ARG(7)));
        });
        case DYYYConfirmShapeOOOOOIBOOO: return imp_implementationWithBlock(^(id owner, id a, id b, id c, id d, id e, int secret, BOOL fifa, id h, id i, id j) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), DYYYConfirmBox(d), DYYYConfirmBox(e), @(secret), @(fifa), DYYYConfirmBox(h), DYYYConfirmBox(i), DYYYConfirmBox(j)];
            GATE(((void (*)(id, SEL, id, id, id, id, id, int, BOOL, id, id, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), ARG(3), ARG(4), secret, fifa, ARG(7), ARG(8), ARG(9)));
        });
        case DYYYConfirmShapeB: return imp_implementationWithBlock(^(id owner, BOOL a) {
            NSArray *args = @[@(a)];
            GATE(((void (*)(id, SEL, BOOL))original)(owner, selector, a));
        });
        case DYYYConfirmShapeQ: return imp_implementationWithBlock(^(id owner, unsigned long long a) {
            NSArray *args = @[@(a)];
            GATE(((void (*)(id, SEL, unsigned long long))original)(owner, selector, a));
        });
        case DYYYConfirmShapeS: return imp_implementationWithBlock(^(id owner, long long a) {
            NSArray *args = @[@(a)];
            GATE(((void (*)(id, SEL, long long))original)(owner, selector, a));
        });
        case DYYYConfirmShapeP: return imp_implementationWithBlock(^(id owner, CGPoint a) {
            NSArray *args = @[];
            GATE(((void (*)(id, SEL, CGPoint))original)(owner, selector, a));
        });
        case DYYYConfirmShapeBO: return imp_implementationWithBlock(^(id owner, BOOL a, id b) {
            NSArray *args = @[@(a), DYYYConfirmBox(b)];
            GATE(((void (*)(id, SEL, BOOL, id))original)(owner, selector, a, ARG(1)));
        });
        case DYYYConfirmShapeBOBO: return imp_implementationWithBlock(^(id owner, BOOL a, id b, BOOL c, id d) {
            NSArray *args = @[@(a), DYYYConfirmBox(b), @(c), DYYYConfirmBox(d)];
            GATE(((void (*)(id, SEL, BOOL, id, BOOL, id))original)(owner, selector, a, ARG(1), c, ARG(3)));
        });
        case DYYYConfirmShapeOOBO: return imp_implementationWithBlock(^(id owner, id a, id b, BOOL c, id d) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), @(c), DYYYConfirmBox(d)];
            GATE(((void (*)(id, SEL, id, id, BOOL, id))original)(owner, selector, ARG(0), ARG(1), c, ARG(3)));
        });
        case DYYYConfirmShapeOBO: return imp_implementationWithBlock(^(id owner, id a, BOOL b, id c) {
            NSArray *args = @[DYYYConfirmBox(a), @(b), DYYYConfirmBox(c)];
            GATE(((void (*)(id, SEL, id, BOOL, id))original)(owner, selector, ARG(0), b, ARG(2)));
        });
        case DYYYConfirmShapeOOQO: return imp_implementationWithBlock(^(id owner, id a, id b, unsigned long long c, id d) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), @(c), DYYYConfirmBox(d)];
            GATE(((void (*)(id, SEL, id, id, unsigned long long, id))original)(owner, selector, ARG(0), ARG(1), c, ARG(3)));
        });
        case DYYYConfirmShapeOQQO: return imp_implementationWithBlock(^(id owner, id a, unsigned long long b, unsigned long long c, id d) {
            NSArray *args = @[DYYYConfirmBox(a), @(b), @(c), DYYYConfirmBox(d)];
            GATE(((void (*)(id, SEL, id, unsigned long long, unsigned long long, id))original)(owner, selector, ARG(0), b, c, ARG(3)));
        });
        case DYYYConfirmShapeF7: return imp_implementationWithBlock(^(id owner, id a, id b, id c, id d, id e, id f, double padding) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), DYYYConfirmBox(d), DYYYConfirmBox(e), DYYYConfirmBox(f), @(padding)];
            GATE(((void (*)(id, SEL, id, id, id, id, id, id, double))original)(owner, selector, ARG(0), ARG(1), ARG(2), ARG(3), ARG(4), ARG(5), padding));
        });
        case DYYYConfirmShapeF9: return imp_implementationWithBlock(^(id owner, id a, id b, id c, id d, id e, id f, double padding, BOOL force, id view) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), DYYYConfirmBox(d), DYYYConfirmBox(e), DYYYConfirmBox(f), @(padding), @(force), DYYYConfirmBox(view)];
            GATE(((void (*)(id, SEL, id, id, id, id, id, id, double, BOOL, id))original)(owner, selector, ARG(0), ARG(1), ARG(2), ARG(3), ARG(4), ARG(5), padding, force, ARG(8)));
        });
        case DYYYConfirmShapeF11: return imp_implementationWithBlock(^(id owner, id a, id b, id c, id d, id e, id f, id g, double padding, BOOL force, id view, BOOL block) {
            NSArray *args = @[DYYYConfirmBox(a), DYYYConfirmBox(b), DYYYConfirmBox(c), DYYYConfirmBox(d), DYYYConfirmBox(e), DYYYConfirmBox(f), DYYYConfirmBox(g), @(padding), @(force), DYYYConfirmBox(view), @(block)];
            GATE(((void (*)(id, SEL, id, id, id, id, id, id, id, double, BOOL, id, BOOL))original)(owner, selector, ARG(0), ARG(1), ARG(2), ARG(3), ARG(4), ARG(5), ARG(6), padding, force, ARG(9), block));
        });
    }
#undef GATE
#undef ARG
    return NULL;
}

static BOOL DYYYConfirmFeedAction(id button, DYYYConfirmActionType *action) {
    for (NSString *key in @[@"accessibilityLabel", @"accessibilityIdentifier", @"imageNameString"]) {
        id text = DYYYConfirmRead(button, key);
        if (![text isKindOfClass:NSString.class]) continue;
        NSString *lower = [text lowercaseString];
        if ([text containsString:@"收藏"] || [lower containsString:@"favorite"] || [lower containsString:@"collect"]) {
            *action = DYYYConfirmActionFavorite; return YES;
        }
        if ([text containsString:@"点赞"] || [lower containsString:@"digg"] || [lower containsString:@"icon_like"]) {
            *action = DYYYConfirmActionLike; return YES;
        }
    }
    return NO;
}

static void DYYYConfirmInstallFeedButtonHook(void) {
    static BOOL installed[2];
    NSArray *classes = @[@"AWEFeedVideoButton", @"AWEFeedRelatedVideoCardInteractionButton"];
    for (NSUInteger index = 0; index < classes.count; index++) {
        if (installed[index]) continue;
        Class cls = NSClassFromString(classes[index]);
        SEL selector = NSSelectorFromString(@"touchUpInsideBlock");
        Method method = class_getInstanceMethod(cls, selector);
        if (!method) continue;
        NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
        if (signature.methodReturnType[0] != '@' || signature.numberOfArguments != 2) continue;
        IMP original = method_getImplementation(method);
        IMP replacement = imp_implementationWithBlock(^id(id owner) {
            id callback = ((id (*)(id, SEL))original)(owner, selector);
            NSMethodSignature *blockSignature = DYYYConfirmBlockSignature(callback);
            if (!blockSignature || blockSignature.methodReturnType[0] != 'v' || blockSignature.numberOfArguments != 1) return callback;
            dispatch_block_t block = [callback copy];
            __weak id weakOwner = owner;
            return [^{
                id button = weakOwner;
                if (!button) return;
                DYYYConfirmActionType action;
                if (!DYYYConfirmFeedAction(button, &action) || !DYYYConfirmEnabled(action)) { block(); return; }
                DYYYConfirmGuard(action, DYYYConfirmIntentToggle, button, nil, ^{
                    if (((id (*)(id, SEL))original)(button, selector) != block) {
                        [DYYYConfirmPrompt showStaleNotice];
                        return;
                    }
                    block();
                }, nil, nil);
            } copy];
        });
        class_replaceMethod(cls, selector, replacement, method_getTypeEncoding(method));
        installed[index] = YES;
    }
}

void DYYYInstallConfirmationHooks(void) {
    static BOOL installed[sizeof(DYYYConfirmHooks) / sizeof(DYYYConfirmHooks[0])];
    NSUInteger added = 0;
    for (NSUInteger i = 0; i < sizeof(DYYYConfirmHooks) / sizeof(DYYYConfirmHooks[0]); i++) {
        if (installed[i]) continue;
        const DYYYConfirmHook *hook = &DYYYConfirmHooks[i];
        Class cls = NSClassFromString(@(hook->className));
        if (!cls) continue;
        BOOL isClassMethod = hook->selectorName[0] == '+';
        if (isClassMethod) cls = object_getClass(cls);
        SEL selector = sel_registerName(hook->selectorName + (isClassMethod ? 1 : 0));
        Method method = class_getInstanceMethod(cls, selector);
        if (!method) continue;
        if (!DYYYConfirmMatches(method, hook->shape)) {
            installed[i] = YES;
            NSLog(@"[DYYY][操作确认] Signature mismatch: %s %s", hook->className, hook->selectorName);
            continue;
        }
        IMP replacement = DYYYConfirmReplacement(hook, selector, method_getImplementation(method));
        if (!replacement) continue;
        class_replaceMethod(cls, selector, replacement, method_getTypeEncoding(method));
        installed[i] = YES;
        added++;
    }
    DYYYConfirmInstallFeedButtonHook();
    if (added) NSLog(@"[DYYY][操作确认] Installed %lu action hooks", (unsigned long)added);
}

void DYYYStartConfirmationHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            DYYYConfirmEnsureDefaults();
            DYYYInstallConfirmationHooks();
            for (NSNumber *delay in @[ @1, @3, @10 ]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                                   DYYYInstallConfirmationHooks();
                               });
            }
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                            object:nil
                                                             queue:NSOperationQueue.mainQueue
                                                        usingBlock:^(__unused NSNotification *notification) {
                                                            DYYYInstallConfirmationHooks();
                                                        }];
        });
    });
}
