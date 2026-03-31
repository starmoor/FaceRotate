// FaceRotate UI 本地化（仅 Preferences bundle 使用；简体中文 / English / Русский，默认跟随系统）

#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NSString *FRReadLangPref(void);
void FRInvalidateLangCache(void);
int FRResolvedLangCode(void);
void FRWriteLangPref(NSString *code);
NSString *FRLoc(NSString *zh, NSString *en, NSString *ru);
NSString *FRCurrentLangDisplayName(void);
void FRPresentLanguagePicker(UIViewController *vc, UIView *sourceView, void (^onChanged)(void));
