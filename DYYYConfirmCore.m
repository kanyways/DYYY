#import "DYYYConfirmCore.h"
#import "DYYYConfirmPrompt.h"
#import "DYYYCommentBridge.h"
#import "DYYYUtils.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

NSString *const DYYYConfirmLikeEnabledKey = @"DYYYConfirmLike";
NSString *const DYYYConfirmFavoriteEnabledKey = @"DYYYConfirmFavorite";
NSString *const DYYYConfirmFollowEnabledKey = @"DYYYConfirmFollow";
NSString *const DYYYConfirmCommentLikeEnabledKey = @"DYYYConfirmCommentLike";
NSString *const DYYYConfirmCommentDislikeEnabledKey = @"DYYYConfirmCommentDislike";
NSNotificationName const DYYYConfirmThemeDidChangeNotification = @"DYYYConfirmThemeDidChange";

static __thread NSUInteger DYYYConfirmReplayDepth[DYYYConfirmActionCount];
static __thread DYYYConfirmIntent DYYYConfirmReplayIntent[DYYYConfirmActionCount];

void DYYYConfirmEnsureDefaults(void) {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        DYYYConfirmLikeEnabledKey: @NO, DYYYConfirmFavoriteEnabledKey: @NO, DYYYConfirmFollowEnabledKey: @NO,
        DYYYConfirmCommentLikeEnabledKey: @NO, DYYYConfirmCommentDislikeEnabledKey: @NO
    }];
}

BOOL DYYYConfirmEnabled(DYYYConfirmActionType action) {
    NSString *key;
    switch (action) {
        case DYYYConfirmActionLike: key = DYYYConfirmLikeEnabledKey; break;
        case DYYYConfirmActionFavorite: key = DYYYConfirmFavoriteEnabledKey; break;
        case DYYYConfirmActionFollow: key = DYYYConfirmFollowEnabledKey; break;
        case DYYYConfirmActionCommentLike: key = DYYYConfirmCommentLikeEnabledKey; break;
        case DYYYConfirmActionCommentDislike: key = DYYYConfirmCommentDislikeEnabledKey; break;
        default: return NO;
    }
    BOOL enabled = [NSUserDefaults.standardUserDefaults boolForKey:key];
    // 与旧版「关注/收藏二次确认」共存时让旧机制优先，避免连续弹两个确认框。
    if (enabled && action == DYYYConfirmActionFavorite &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"DYYYCollectTips"]) {
        return NO;
    }
    if (enabled && action == DYYYConfirmActionFollow &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"DYYYFollowTips"]) {
        return NO;
    }
    return enabled;
}

BOOL DYYYConfirmIsReplaying(DYYYConfirmActionType action) {
    return action < DYYYConfirmActionCount && DYYYConfirmReplayDepth[action] > 0;
}

id DYYYConfirmRead(id object, NSString *key) {
    if (!object || ![object respondsToSelector:NSSelectorFromString(key)]) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

UIWindow *DYYYConfirmActiveWindow(void) { return [DYYYUtils getActiveWindow]; }

UIColor *DYYYConfirmAccent(DYYYConfirmActionType action) {
    return UIColor.systemTealColor;
}

UIColor *DYYYConfirmAccentForeground(void) {
    UIColor *accent = DYYYConfirmAccent(DYYYConfirmActionLike);
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *trait) {
        CGFloat r = 0, g = 0, b = 0, a = 1;
        [[accent resolvedColorWithTraitCollection:trait] getRed:&r green:&g blue:&b alpha:&a];
        double (^linear)(double) = ^double(double value) {
            return value <= .04045 ? value / 12.92 : pow((value + .055) / 1.055, 2.4);
        };
        double luminance = .2126 * linear(r) + .7152 * linear(g) + .0722 * linear(b);
        return luminance > .179 ? UIColor.blackColor : UIColor.whiteColor;
    }];
}

UIColor *DYYYConfirmCardBackground(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *trait) {
        return trait.userInterfaceStyle == UIUserInterfaceStyleDark ?
            [UIColor colorWithRed:.105 green:.119 blue:.13 alpha:1] : UIColor.whiteColor;
    }];
}

UIUserInterfaceStyle DYYYConfirmUserInterfaceStyle(void) {
    Class cls = NSClassFromString(@"AWEUIThemeManager");
    SEL selector = NSSelectorFromString(@"isLightTheme");
    Method method = class_getClassMethod(cls, selector);
    if (method) {
        NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
        if (signature.numberOfArguments == 2 && strchr("Bc", signature.methodReturnType[0])) {
            BOOL light = ((BOOL (*)(id, SEL))objc_msgSend)(cls, selector);
            return light ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        }
    }
    UIWindow *window = [DYYYUtils getActiveWindow];
    return window.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
}

static NSString *DYYYConfirmCurrentAccountID(void) {
    Class cls = NSClassFromString(@"AWEUserService");
    SEL selector = NSSelectorFromString(@"sharedService");
    Method method = class_getClassMethod(cls, selector);
    if (!method) return @"";
    @try {
        id service = ((id (*)(id, SEL))objc_msgSend)(cls, selector);
        id userID = [service respondsToSelector:NSSelectorFromString(@"userID")] ? [service valueForKey:@"userID"] : nil;
        NSString *value = [userID isKindOfClass:NSString.class] ? userID : [userID isKindOfClass:NSNumber.class] ? [userID stringValue] : nil;
        return value.length && ![value isEqualToString:@"0"] ? value : @"";
    } @catch (__unused NSException *exception) { return @""; }
}
static NSString *DYYYConfirmString(id value) {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return nil;
}

static BOOL DYYYConfirmIsCommentAction(DYYYConfirmActionType action) {
    return action == DYYYConfirmActionCommentLike || action == DYYYConfirmActionCommentDislike;
}

static UIView *DYYYConfirmSourceView(id owner) {
    if ([owner isKindOfClass:UIView.class]) return owner;
    id view = DYYYConfirmRead(owner, @"view");
    if ([view isKindOfClass:UIView.class]) return view;
    for (NSUInteger i = 0; owner && i < 16; i++) {
        view = DYYYConfirmRead(DYYYConfirmRead(owner, @"rl_cachedVirtualView"), @"renderedView");
        if ([view isKindOfClass:UIView.class]) return view;
        view = DYYYConfirmRead(DYYYConfirmRead(owner, @"delegate"), @"mountedView");
        if ([view isKindOfClass:UIView.class]) return view;
        owner = DYYYConfirmRead(owner, @"rl_superComponent");
    }
    return nil;
}

static id DYYYConfirmFindModel(id root, DYYYConfirmActionType action, NSUInteger depth, NSHashTable *visited) {
    if (!root || depth > 4 || [visited containsObject:root]) return nil;
    [visited addObject:root];
    if (action == DYYYConfirmActionFollow) {
        Class profileCell = NSClassFromString(@"AWEProfileHeaderFollowAreaCell");
        if (profileCell && [root isKindOfClass:profileCell]) {
            id context = DYYYConfirmRead(root, @"context");
            return DYYYConfirmRead(context, @"userModel") ?: DYYYConfirmRead(DYYYConfirmRead(root, @"relationView"), @"userModel") ?: context;
        }
        id userModel = DYYYConfirmRead(root, @"userModel");
        if (userModel && (DYYYConfirmRead(userModel, @"userID") || DYYYConfirmRead(userModel, @"userId") ||
                          DYYYConfirmRead(userModel, @"secUserID") || DYYYConfirmRead(userModel, @"uid"))) {
            return userModel;
        }
        if (DYYYConfirmRead(root, @"userID") || DYYYConfirmRead(root, @"userIDStr") || DYYYConfirmRead(root, @"userId") ||
            DYYYConfirmRead(root, @"secUserID") || DYYYConfirmRead(root, @"secUserId") || DYYYConfirmRead(root, @"uid")) return root;
    } else if (DYYYConfirmIsCommentAction(action)) {
        if (DYYYConfirmRead(root, @"commentID")) return root;
    } else if (DYYYConfirmRead(root, @"userDigged") || DYYYConfirmRead(root, @"userFavorited") || DYYYConfirmRead(root, @"isCollected") ||
               DYYYConfirmRead(root, @"commentID") || DYYYConfirmRead(root, @"roomID")) {
        return root;
    }
    NSArray *keys = action == DYYYConfirmActionFollow ?
        @[@"userModel", @"followContext", @"headerContext", @"context", @"relationView",
          @"currentOwner", @"currentUser", @"user", @"userProfile", @"viewModel", @"store",
          @"realShowAuthor", @"author", @"owner", @"model", @"aweme", @"awemeModel", @"room", @"data"] :
        DYYYConfirmIsCommentAction(action) ?
        @[@"commentModel", @"comment", @"detailModel", @"model", @"viewModel", @"cellModel", @"data", @"context"] :
        @[@"aweme", @"awemeModel", @"model", @"viewModel", @"interactor", @"context",
          @"cellModel", @"room", @"store", @"data", @"comment"];
    for (NSString *key in keys) {
        id model = DYYYConfirmFindModel(DYYYConfirmRead(root, key), action, depth + 1, visited);
        if (model) return model;
    }
    return nil;
}

static id DYYYConfirmModel(id root, DYYYConfirmActionType action) {
    id bound = DYYYConfirmIsCommentAction(action) ? DYYYCommentBoundModel(root) : nil;
    if (bound) return bound;
    id model = DYYYConfirmFindModel(root, action, 0, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
    if (model) return model;
    if (DYYYConfirmIsCommentAction(action)) {
        id component = root;
        for (NSUInteger i = 0; component && i < 16; i++) {
            UIView *view = DYYYConfirmSourceView(component);
            for (NSUInteger j = 0; view && j < 24; j++, view = view.superview) {
                model = DYYYConfirmFindModel(view, action, 0, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
                if (model) return model;
                if ([view isKindOfClass:UITableViewCell.class] || [view isKindOfClass:UICollectionViewCell.class]) break;
            }
            component = DYYYConfirmRead(component, @"rl_superComponent");
        }
    }
    UIResponder *responder = DYYYConfirmIsCommentAction(action) ? DYYYConfirmSourceView(root) : nil;
    if (!responder && [root isKindOfClass:UIResponder.class]) responder = [root nextResponder];
    for (NSUInteger i = 0; responder && i < 24; i++, responder = responder.nextResponder) {
        model = DYYYConfirmFindModel(responder, action, 0, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
        if (model) return model;
    }
    return nil;
}

static NSString *DYYYConfirmIdentity(id model) {
    for (NSString *key in @[@"commentID", @"userID", @"userIDStr", @"userId", @"secUserID", @"secUserId", @"uid", @"itemID", @"roomID", @"aid"]) {
        NSString *value = DYYYConfirmString(DYYYConfirmRead(model, key));
        if (value.length) return [key stringByAppendingFormat:@":%@", value];
    }
    if ([model isKindOfClass:NSString.class] || [model isKindOfClass:NSNumber.class]) return DYYYConfirmString(model);
    return model ? [NSString stringWithFormat:@"%p", model] : nil;
}

static NSNumber *DYYYConfirmFollowState(long long status) {
    switch (status) {
        case 0: return @NO;
        case 1: case 2: case 4: return @YES;
        default: return nil;
    }
}

static NSNumber *DYYYConfirmState(id model, DYYYConfirmActionType action) {
    if (action == DYYYConfirmActionFollow) {
        id shouldFollow = DYYYConfirmRead(model, @"shouldFollowWhenTappedFollowButton");
        if ([shouldFollow isKindOfClass:NSNumber.class]) return @(![shouldFollow boolValue]);
        id following = DYYYConfirmRead(model, @"following");
        if ([following isKindOfClass:NSNumber.class]) return @([following boolValue]);
        id followInfo = DYYYConfirmRead(model, @"followInfo");
        id status = DYYYConfirmRead(model, @"followStatus") ?: DYYYConfirmRead(followInfo, @"followStatus");
        if ([status isKindOfClass:NSNumber.class]) {
            return DYYYConfirmFollowState([status longLongValue]);
        }
        return nil;
    }
    NSArray *keys = action == DYYYConfirmActionCommentDislike ? @[@"userBuried"] :
                    action == DYYYConfirmActionCommentLike ? @[@"userDigged", @"isLiked", @"isDigged", @"liked"] :
                    action == DYYYConfirmActionLike ? @[@"userDigged", @"isLiked"] :
                    @[@"userFavorited", @"isCollected", @"collectStatus", @"isFavorite"];
    for (NSString *key in keys) {
        id value = DYYYConfirmRead(model, key);
        if ([value isKindOfClass:NSNumber.class]) return value;
    }
    return nil;
}

static NSNumber *DYYYConfirmActionState(id owner, id model, DYYYConfirmActionType action) {
    if (action == DYYYConfirmActionFollow) {
        Class component = NSClassFromString(@"AWEProfileFollowAreaFollowComponent");
        id context = DYYYConfirmRead(owner, @"headerContext");
        SEL effectiveStatus = NSSelectorFromString(@"effectiveFollowStatusWithHeaderContext:");
        Method method = class_getClassMethod(component, effectiveStatus);
        if (context && method && [owner isKindOfClass:component]) {
            NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
            if (signature.numberOfArguments == 3 && signature.methodReturnType[0] == 'q' &&
                [signature getArgumentTypeAtIndex:2][0] == '@') {
                NSNumber *state = DYYYConfirmFollowState(((long long (*)(id, SEL, id))objc_msgSend)(component, effectiveStatus, context));
                if (state) return state;
            }
        }
        NSNumber *visibleState = DYYYConfirmState(DYYYConfirmRead(owner, @"relationView"), action);
        if (visibleState) return visibleState;
        return DYYYConfirmState(model, action) ?: DYYYConfirmState(owner, action);
    }
    return DYYYConfirmState(model, action) ?: DYYYConfirmState(owner, action);
}

static BOOL DYYYConfirmEqual(id a, id b) { return a == b || [a isEqual:b]; }

@interface DYYYConfirmRequestTicket : NSObject
@property(nonatomic) DYYYConfirmActionType action;
@property(nonatomic) DYYYConfirmIntent intent;
@property(nonatomic) NSTimeInterval deadline;
@property(nonatomic) BOOL consumed;
@property(nonatomic, copy) NSString *identity;
@end
@implementation DYYYConfirmRequestTicket
@end

static char DYYYConfirmTicketKey;
static void DYYYConfirmMarkRequest(id request, id owner, DYYYConfirmActionType action, DYYYConfirmIntent intent, BOOL replace) {
    if (!request) return;
    NSString *cls = NSStringFromClass([request class]);
    if (![@[@"AWEInteractionDiggConfig", @"AWEInteractionToggleFavoriteAwemeConfig", @"AWEUserRelationContext", @"IESLiveUserFollowModel"] containsObject:cls]) return;
    if (!replace && objc_getAssociatedObject(request, &DYYYConfirmTicketKey)) return;
    NSString *identity = DYYYConfirmIdentity(DYYYConfirmModel(request, action) ?: DYYYConfirmModel(owner, action));
    if (!identity) return;
    DYYYConfirmRequestTicket *ticket = [DYYYConfirmRequestTicket new];
    ticket.action = action;
    ticket.intent = intent;
    ticket.deadline = NSProcessInfo.processInfo.systemUptime + 30;
    ticket.identity = identity;
    objc_setAssociatedObject(request, &DYYYConfirmTicketKey, ticket, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DYYYConfirmRunApproved(DYYYConfirmActionType action, DYYYConfirmIntent intent,
                               dispatch_block_t operation, dispatch_block_t confirmedUnfollow) {
    BOOL unfollow = action == DYYYConfirmActionFollow && intent == DYYYConfirmIntentRemove;
    DYYYConfirmIntent previousIntent = DYYYConfirmReplayIntent[action];
    DYYYConfirmReplayDepth[action]++;
    DYYYConfirmReplayIntent[action] = intent;
    @try {
        if (unfollow && confirmedUnfollow) confirmedUnfollow();
        else operation();
    } @finally {
        DYYYConfirmReplayIntent[action] = previousIntent;
        DYYYConfirmReplayDepth[action]--;
    }
}

void DYYYConfirmGuard(DYYYConfirmActionType action, DYYYConfirmIntent intent, id owner, id subject,
                 dispatch_block_t operation, dispatch_block_t cancellation, dispatch_block_t confirmedUnfollow) {
    if (!operation) return;
    if (!DYYYConfirmEnabled(action)) {
        operation();
        return;
    }
    if (DYYYConfirmIsReplaying(action)) {
        DYYYConfirmIntent approvedIntent = intent == DYYYConfirmIntentToggle ? DYYYConfirmReplayIntent[action] : intent;
        DYYYConfirmMarkRequest(subject, owner, action, approvedIntent, NO);
        operation();
        return;
    }
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            DYYYConfirmGuard(action, intent, owner, subject, operation, cancellation, confirmedUnfollow);
        });
        return;
    }
    DYYYConfirmRequestTicket *ticket = subject ? objc_getAssociatedObject(subject, &DYYYConfirmTicketKey) : nil;
    if (ticket && !ticket.consumed && ticket.action == action &&
        (action != DYYYConfirmActionFollow || ticket.intent == intent || intent == DYYYConfirmIntentToggle) &&
        ticket.deadline >= NSProcessInfo.processInfo.systemUptime &&
        DYYYConfirmEqual(ticket.identity, DYYYConfirmIdentity(DYYYConfirmModel(subject, action) ?: DYYYConfirmModel(owner, action)))) {
        ticket.consumed = YES;
        DYYYConfirmRunApproved(action, ticket.intent, operation, confirmedUnfollow);
        return;
    }
    id root = subject ?: owner;
    BOOL scalarSubject = [subject isKindOfClass:NSString.class] || [subject isKindOfClass:NSNumber.class];
    id model = scalarSubject ? subject : DYYYConfirmModel(root, action) ?: DYYYConfirmModel(owner, action);
    NSString *identity = DYYYConfirmIdentity(model);
    NSString *ownerIdentity = DYYYConfirmIdentity(DYYYConfirmModel(owner, action));
    NSNumber *state = DYYYConfirmActionState(owner, model, action);
    BOOL commentAction = DYYYConfirmIsCommentAction(action);
    if (commentAction && (!identity.length || (intent == DYYYConfirmIntentToggle && !state))) {
        if (cancellation) cancellation();
        NSLog(@"[DYYY][操作确认] Comment binding unavailable: %@ (identity=%d, state=%d)", NSStringFromClass([owner class]), identity.length > 0, state != nil);
        [DYYYUtils showToast:@"暂未读取到评论状态，请稍后重试"];
        return;
    }
    id binding = commentAction ? DYYYCommentBindingToken(owner) : nil;
    NSNumber *bindingVisible = binding ? DYYYCommentBindingVisible(owner) : nil;
    NSString *account = DYYYConfirmCurrentAccountID();
    DYYYConfirmActionType oppositeAction = action == DYYYConfirmActionCommentLike ? DYYYConfirmActionCommentDislike : DYYYConfirmActionCommentLike;
    NSNumber *oppositeState = commentAction ? DYYYConfirmState(model, oppositeAction) : nil;
    UIView *sourceView = DYYYConfirmSourceView(owner);
    UIWindow *sourceWindow = sourceView.window;
    DYYYConfirmIntent effectiveIntent = intent;
    if (intent == DYYYConfirmIntentToggle && state) {
        effectiveIntent = state.boolValue ? DYYYConfirmIntentRemove : DYYYConfirmIntentAdd;
    }
    NSString *name = action == DYYYConfirmActionFollow ?
        DYYYConfirmString(DYYYConfirmRead(model, @"nickname") ?: DYYYConfirmRead(model, @"nickName")) : nil;
    BOOL isComment = commentAction || DYYYConfirmRead(model, @"commentID") != nil;
    [DYYYConfirmPrompt presentForAction:action intent:effectiveIntent name:name isComment:isComment
                         decision:^(BOOL confirmed) {
        if (!confirmed) {
            if (cancellation) cancellation();
            return;
        }
        id current = scalarSubject ? subject : DYYYConfirmModel(root, action) ?: DYYYConfirmModel(owner, action);
        BOOL valid = UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
                     DYYYConfirmEqual(account, DYYYConfirmCurrentAccountID()) &&
                     (!binding || DYYYCommentBindingToken(owner) == binding) &&
                     (!bindingVisible.boolValue || [DYYYCommentBindingVisible(owner) boolValue]) &&
                     DYYYConfirmEqual(identity, DYYYConfirmIdentity(current)) &&
                     DYYYConfirmEqual(ownerIdentity, DYYYConfirmIdentity(DYYYConfirmModel(owner, action))) &&
                     DYYYConfirmEqual(state, DYYYConfirmActionState(owner, current, action)) &&
                     (!commentAction || DYYYConfirmEqual(oppositeState, DYYYConfirmState(current, oppositeAction))) &&
                     (!sourceWindow || (DYYYConfirmSourceView(owner) == sourceView && sourceView.window == sourceWindow));
        if (!valid) {
            if (cancellation) cancellation();
            [DYYYConfirmPrompt showStaleNotice];
            return;
        }
        DYYYConfirmMarkRequest(subject, owner, action, effectiveIntent, YES);
        DYYYConfirmRunApproved(action, effectiveIntent, operation, confirmedUnfollow);
    }];
}
