// SpringBoard 方向仲裁编排器：
// 与 Logos Hook 薄胶水层（Tweak.xm）解耦，负责 TRAArbiter / LegacyManager 弱引用登记、
// 防抖触发 TrueDepth 人脸采样、方向覆盖与过渡期延迟驱动、以及 Darwin 通知响应。

#pragma once

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

void FRArbiterInit(void);

// TraitsArbiter 路径（iOS 16+）
void FRArbiterRegisterTRAArbiter(id arbiter);
void FRArbiterNoteParticipantArbitration(id context);
long long FRArbiterHandleTraitsValidation(long long rawNonFlat);

// Legacy 路径（iOS 15）
void FRArbiterRegisterLegacyManager(id manager);
BOOL FRArbiterIsReplayingLegacyUpdate(void);
long long FRArbiterHandleLegacyOrientation(long long orientation);

// Darwin 通知响应
void FRArbiterHandlePrefsReload(BOOL isStartup);
void FRArbiterHandleStatusRequest(void);
void FRArbiterHandleDisplayStatusChanged(void);

// 运行态只读查询（供诊断快照使用）
long long FRArbiterCurrentOverrideOri(void);
long long FRArbiterLastRawNonFlat(void);
BOOL FRArbiterIsPollInFlight(void);
NSUInteger FRArbiterTrackedCount(void);

#ifdef __cplusplus
}
#endif
