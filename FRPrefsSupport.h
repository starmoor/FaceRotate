// Preferences bundle 共享基础设施：偏好读写、PSSpecifier 构造、遥测文案格式化与系统设置跳转。

#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdint.h>

enum {
    kFRGroupCell      = 0,
    kFRTitleValueCell = 4,
    kFRSliderCell     = 5,
    kFRSwitchCell     = 6,
    kFRButtonCell     = 13,
};

// PSSpecifier / Runtime Helpers
NSString *FRSpecIdent(id sp);
void FRSpecSetProp(id sp, id val, NSString *key);
IMP FRSuperIMP(Class cls, SEL sel);
id FRMakeSpec(NSString *name, id target, SEL setSel, SEL getSel, long cellType, NSString *ident);
id FRMakeGroupSpec(NSString *ident, NSString *name, NSString *footer);
void FRSetButtonAction(id spec, SEL action);

// Preferences I/O
int FRReadPrefInt(CFStringRef key, int defVal, int lo, int hi);
BOOL FRReadPrefBool(CFStringRef key, BOOL defVal);
NSArray<NSString *> *FRReadBlacklistPref(void);
NSUInteger FRReadBlacklistCount(void);
void FRWritePrefValue(CFStringRef key, CFPropertyListRef value);
void FRWriteBlacklistPref(NSSet<NSString *> *set);
void FRResetTuningDefaults(void);

// Telemetry Formatting & System Actions
NSString *FRFormatRuntimeStatus(uint64_t stateBits);
UIColor *FRStatusDetailColor(uint64_t stateBits);
NSString *FRFormatLastSample(uint64_t samplePacked);
void FROpenAttentionSettings(void);
