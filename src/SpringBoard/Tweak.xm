// FaceRotate SpringBoard Hook 薄胶水层：
// 仅负责安装 iOS 16+ TraitsArbiterPath / iOS 15 LegacyOrientationPath Hook 与 Darwin 通知路由，
// 仲裁状态机与驱动编排下沉至 FROrientationArbiter，上下文与传感器分别在 FRSBContext / FRFaceSensor。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#include "FRCommon.h"
#include "FRSBContext.h"
#include "FRFaceSensor.h"
#include "FROrientationArbiter.h"
#include "FRUpdateCheck.h"

#pragma mark - Private Interfaces

@interface SBTraitsSceneParticipantDelegate : NSObject
@end

@interface TRAArbiter : NSObject
@end

@interface TRAArbitrationDeviceOrientationInputs : NSObject
@property (nonatomic, readonly) long long currentDeviceOrientation;
@property (nonatomic, readonly) long long nonFlatDeviceOrientation;
- (instancetype)initWithCurrentDeviceOrientation:(long long)cur nonFlatDeviceOrientation:(long long)nonFlat;
@end

@interface TRAArbitrationInputs : NSObject
@property (nonatomic, readonly) id interfaceIdiomInputs;
@property (nonatomic, readonly) id userInterfaceStyleInputs;
@property (nonatomic, readonly) TRAArbitrationDeviceOrientationInputs *deviceOrientationInputs;
@property (nonatomic, readonly) id keyboardInputs;
@property (nonatomic, readonly) id ambientPresentationInputs;
- (instancetype)initWithInterfaceIdiomInputs:(id)idiom
                    userInterfaceStyleInputs:(id)style
                     deviceOrientationInputs:(id)devOri
                              keyboardInputs:(id)kbd
                   ambientPresentationInputs:(id)ambient;
- (instancetype)initWithInterfaceIdiomInputs:(id)idiom
                     deviceOrientationInputs:(id)devOri
                              keyboardInputs:(id)kbd
                   ambientPresentationInputs:(id)ambient;
@end

@interface SBDeviceOrientationUpdateManager : NSObject
@end

#pragma mark - Darwin Notification Handlers

static void PrefsChangedNote(CFNotificationCenterRef c, void *o, CFStringRef n,
                             const void *obj, CFDictionaryRef ui) {
    FRArbiterHandlePrefsReload(NO);
}

static void StatusRequestNote(CFNotificationCenterRef c, void *o, CFStringRef n,
                              const void *obj, CFDictionaryRef ui) {
    FRArbiterHandleStatusRequest();
}

static void DisplayStatusNote(CFNotificationCenterRef c, void *o, CFStringRef n,
                              const void *obj, CFDictionaryRef ui) {
    FRArbiterHandleDisplayStatusChanged();
}

static void DiagRequestNote(CFNotificationCenterRef c, void *o, CFStringRef n,
                            const void *obj, CFDictionaryRef ui) {
    dispatch_async(dispatch_get_main_queue(), ^{
        FRDumpDiagSnapshot(FRArbiterCurrentOverrideOri(),
                           FRArbiterLastRawNonFlat(),
                           FRArbiterIsPollInFlight(),
                           FRArbiterTrackedCount());
    });
}

#pragma mark - Hook Group: iOS 16–17 TraitsArbiter

%group TraitsArbiterPath

%hook TRAArbiter

- (void)setNeedsUpdateArbitrationWithContext:(id)context {
    FRArbiterRegisterTRAArbiter(self);
    FRArbiterNoteParticipantArbitration(context);
    %orig(context);
}

- (void)_setNeedsUpdateArbitrationWithReason:(id)reason animated:(BOOL)animated {
    FRArbiterRegisterTRAArbiter(self);
    %orig(reason, animated);
}

%end

%hook SBTraitsSceneParticipantDelegate

- (void)updatePreferencesForParticipant:(id)participant updater:(id)updater {
    %orig(participant, updater);

    NSString *bid = nil;
    if ([self respondsToSelector:@selector(sceneHandle)]) {
        id sh = ((id (*)(id, SEL))objc_msgSend)(self, @selector(sceneHandle));
        if (sh && [sh respondsToSelector:@selector(application)]) {
            id app = ((id (*)(id, SEL))objc_msgSend)(sh, @selector(application));
            if (app && [app respondsToSelector:@selector(bundleIdentifier)]) {
                bid = ((id (*)(id, SEL))objc_msgSend)(app, @selector(bundleIdentifier));
            }
        }
    }
    if (![bid isKindOfClass:[NSString class]] && [self respondsToSelector:@selector(scene)]) {
        id sc = ((id (*)(id, SEL))objc_msgSend)(self, @selector(scene));
        if (sc && [sc respondsToSelector:@selector(clientProcess)]) {
            id proc = ((id (*)(id, SEL))objc_msgSend)(sc, @selector(clientProcess));
            if (proc && [proc respondsToSelector:@selector(bundleIdentifier)]) {
                bid = ((id (*)(id, SEL))objc_msgSend)(proc, @selector(bundleIdentifier));
            }
        }
    }
    if (![bid isKindOfClass:[NSString class]] || bid.length == 0) return;

    NSUInteger mask = 0;
    if ([self respondsToSelector:@selector(_supportedOrientations)]) {
        mask = ((NSUInteger (*)(id, SEL))objc_msgSend)(self, @selector(_supportedOrientations));
    }
    long long prefOri = 0;
    if ([self respondsToSelector:@selector(_preferredOrientation)]) {
        prefOri = ((long long (*)(id, SEL))objc_msgSend)(self, @selector(_preferredOrientation));
    }
    if (mask == 0 && [participant respondsToSelector:@selector(orientationPreferences)]) {
        id prefs = ((id (*)(id, SEL))objc_msgSend)(participant, @selector(orientationPreferences));
        if (prefs && [prefs respondsToSelector:@selector(supportedOrientations)]) {
            mask = ((NSUInteger (*)(id, SEL))objc_msgSend)(prefs, @selector(supportedOrientations));
        }
    }
    FRUpdateSceneOrientationMask(bid, mask, prefOri);
}

%end

%hook SBTraitsInputsOrientationLockValidator

- (TRAArbitrationInputs *)validateInputs:(TRAArbitrationInputs *)inputs withContext:(id)context {
    TRAArbitrationInputs *res = %orig(inputs, context);
    if (!res) return res;

    long long overrideOri = FRArbiterHandleTraitsValidation(res.deviceOrientationInputs.nonFlatDeviceOrientation);
    if (overrideOri == 0) {
        return res;
    }

    Class devOriCls = objc_getClass("TRAArbitrationDeviceOrientationInputs");
    Class inputsCls = objc_getClass("TRAArbitrationInputs");
    if (!devOriCls || !inputsCls) return res;

    TRAArbitrationDeviceOrientationInputs *newDevOri =
        [[devOriCls alloc] initWithCurrentDeviceOrientation:overrideOri nonFlatDeviceOrientation:overrideOri];

    TRAArbitrationInputs *newInputs = nil;
    if ([inputsCls instancesRespondToSelector:@selector(initWithInterfaceIdiomInputs:userInterfaceStyleInputs:deviceOrientationInputs:keyboardInputs:ambientPresentationInputs:)]) {
        newInputs = [[inputsCls alloc] initWithInterfaceIdiomInputs:res.interfaceIdiomInputs
                                           userInterfaceStyleInputs:res.userInterfaceStyleInputs
                                            deviceOrientationInputs:newDevOri
                                                     keyboardInputs:res.keyboardInputs
                                          ambientPresentationInputs:res.ambientPresentationInputs];
    } else if ([inputsCls instancesRespondToSelector:@selector(initWithInterfaceIdiomInputs:deviceOrientationInputs:keyboardInputs:ambientPresentationInputs:)]) {
        newInputs = [[inputsCls alloc] initWithInterfaceIdiomInputs:res.interfaceIdiomInputs
                                            deviceOrientationInputs:newDevOri
                                                     keyboardInputs:res.keyboardInputs
                                          ambientPresentationInputs:res.ambientPresentationInputs];
    }

    return newInputs ?: res;
}

%end

%end // TraitsArbiterPath

#pragma mark - Hook Group: iOS 15 Fallback

%group LegacyOrientationPath

%hook SBDeviceOrientationUpdateManager

- (void)_enqueueOrientationUpdateToDeviceOrientation:(long long)orientation {
    FRArbiterRegisterLegacyManager(self);
    if (FRArbiterIsReplayingLegacyUpdate()) {
        %orig(orientation);
        return;
    }
    long long finalOri = FRArbiterHandleLegacyOrientation(orientation);
    %orig(finalOri);
}

%end

%end // LegacyOrientationPath

#pragma mark - Constructor & Cleanup

%ctor {
    FRArbiterInit();
    FRSBContextInit();
    FRFaceSensorInit();

    if (objc_getClass("SBTraitsInputsOrientationLockValidator") != Nil) {
        FRSetUsingLegacyPath(NO);
        %init(TraitsArbiterPath);
    } else if (objc_getClass("SBDeviceOrientationUpdateManager") != Nil) {
        FRSetUsingLegacyPath(YES);
        %init(LegacyOrientationPath);
    }

    CFNotificationCenterRef dc = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(dc, NULL, PrefsChangedNote,
                                    CFSTR(FR_NOTE_PREFS_CHANGED), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(dc, NULL, StatusRequestNote,
                                    CFSTR(FR_NOTE_STATUS_REQ), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(dc, NULL, DisplayStatusNote,
                                    CFSTR("com.apple.iokit.hid.displayStatus"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(dc, NULL, DiagRequestNote,
                                    CFSTR(FR_NOTE_DIAG_REQ), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);

    FRPublishRuntimeState(YES);
    FRArbiterHandleStatusRequest();
    FRArbiterHandlePrefsReload(YES);
    FRUpdateCheckStart();
    FRRegisterTrustcacheAsync();
}

%dtor {
    FRFaceSensorInvalidateSync();
}
