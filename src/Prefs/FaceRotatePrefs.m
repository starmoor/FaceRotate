#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <notify.h>
#import <roothide.h>

#include "FRCommon.h"
#import "FRLoc.h"
#import "FRPrefsSupport.h"
#import "FRAppListController.h"

@interface PSListController : UIViewController {
@protected
    NSArray *_specifiers;
}
- (NSArray *)specifiers;
- (void)reloadSpecifiers;
- (void)reloadSpecifier:(id)specifier animated:(BOOL)animated;
- (void)reloadSpecifierID:(NSString *)identifier animated:(BOOL)animated;
- (void)insertSpecifier:(id)specifier afterSpecifierID:(NSString *)afterID animated:(BOOL)animated;
- (void)removeSpecifierID:(NSString *)identifier animated:(BOOL)animated;
- (id)specifierForID:(NSString *)identifier;
- (id)specifierAtIndexPath:(NSIndexPath *)indexPath;
- (NSIndexPath *)indexPathForSpecifier:(id)specifier;
- (UITableView *)table;
@end

#pragma mark - FRRootListController

@interface FRRootListController : PSListController {
    int _renderedLangCode;
    NSTimer *_pollTimer;
    int _stateTok;
    int _sampleTok;
    uint64_t _lastStateBits;
    uint64_t _lastSamplePacked;
    BOOL _showingAttentionBtn;
    id _fgObserver;
    id _langObserver;
}
@end

@implementation FRRootListController

- (instancetype)init {
    self = [super init];
    if (self) {
        _stateTok = -1;
        _sampleTok = -1;
        notify_register_check(FR_NOTE_RUNTIME_STATE, &_stateTok);
        notify_register_check(FR_NOTE_LAST_SAMPLE, &_sampleTok);
    }
    return self;
}

- (void)dealloc {
    [_pollTimer invalidate];
    _pollTimer = nil;
    if (_fgObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_fgObserver];
        _fgObserver = nil;
    }
    if (_langObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_langObserver];
        _langObserver = nil;
    }
    if (_stateTok >= 0) notify_cancel(_stateTok);
    if (_sampleTok >= 0) notify_cancel(_sampleTok);
}

- (void)updateLocalizedTitle {
    self.title = FRLoc(@"随脸旋转", @"FaceRotate", @"FaceRotate");
}

- (uint64_t)readRuntimeState {
    uint64_t st = 0;
    if (_stateTok >= 0) notify_get_state(_stateTok, &st);
    return st;
}

- (uint64_t)readLastSample {
    uint64_t sp = 0;
    if (_sampleTok >= 0) notify_get_state(_sampleTok, &sp);
    return sp;
}

- (BOOL)shouldShowAttentionButtonForState:(uint64_t)st {
    return (st & FRSTATE_SB_ALIVE) &&
           (st & FRSTATE_AW_SUPPORTED) &&
           !(st & FRSTATE_ATTENTION_ON);
}

- (void)requestLiveStatusFromSB {
    notify_post(FR_NOTE_STATUS_REQ);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    CFPreferencesAppSynchronize(CFSTR(FR_PREFS_DOMAIN));
    _renderedLangCode = FRResolvedLangCode();
    _lastStateBits = [self readRuntimeState];
    _lastSamplePacked = [self readLastSample];
    _showingAttentionBtn = [self shouldShowAttentionButtonForState:_lastStateBits];
    [self updateLocalizedTitle];

    __weak typeof(self) weakSelf = self;
    _fgObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationWillEnterForegroundNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s requestLiveStatusFromSB];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(180 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            [s refreshLiveTelemetryIfChanged];
        });
    }];

    _langObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:@FR_NOTE_LANG_CHANGED
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        FRInvalidateLangCache();
        s->_renderedLangCode = FRResolvedLangCode();
        [s updateLocalizedTitle];
        [s reloadSpecifiers];
    }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    CFPreferencesAppSynchronize(CFSTR(FR_PREFS_DOMAIN));
    FRInvalidateLangCache();
    int curLang = FRResolvedLangCode();
    if (curLang != _renderedLangCode) {
        _renderedLangCode = curLang;
        [self updateLocalizedTitle];
        [self reloadSpecifiers];
    } else {
        [self reloadSpecifierID:@"FR_SPEC_BLACKLIST" animated:NO];
    }

    [self requestLiveStatusFromSB];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf refreshLiveTelemetryIfChanged];
    });

    [_pollTimer invalidate];
    _pollTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                  target:self
                                                selector:@selector(onPollTimerTick:)
                                                userInfo:nil
                                                 repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_pollTimer invalidate];
    _pollTimer = nil;
}

- (void)onPollTimerTick:(NSTimer *)timer {
    [self refreshLiveTelemetryIfChanged];
}

- (void)refreshLiveTelemetryIfChanged {
    uint64_t st = [self readRuntimeState];
    uint64_t sm = [self readLastSample];
    BOOL wantBtn = [self shouldShowAttentionButtonForState:st];

    BOOL stateChanged = (st != _lastStateBits);
    BOOL sampleChanged = (sm != _lastSamplePacked);
    _lastStateBits = st;
    _lastSamplePacked = sm;

    if (wantBtn != _showingAttentionBtn) {
        _showingAttentionBtn = wantBtn;
        if (wantBtn) {
            id btn = [self buildAttentionButtonSpecifier];
            if (btn) [self insertSpecifier:btn afterSpecifierID:@"FR_SPEC_STATUS" animated:YES];
        } else {
            [self removeSpecifierID:@"FR_SPEC_ATTENTION_BTN" animated:YES];
        }
    }

    if (stateChanged) {
        [self reloadSpecifierID:@"FR_SPEC_STATUS" animated:NO];
    }
    if (sampleChanged) {
        [self reloadSpecifierID:@"FR_SPEC_SAMPLE" animated:NO];
    }
}

#pragma mark - Specifiers

- (NSString *)tuningFooterText {
    int enterA = FRReadPrefInt(CFSTR(FRKEY_ENTER_ANGLE), FRDEF_ENTER_ANGLE, FRMIN_ENTER_ANGLE, FRMAX_ENTER_ANGLE);
    int hyst = FRReadPrefInt(CFSTR(FRKEY_HYSTERESIS), FRDEF_HYSTERESIS, FRMIN_HYSTERESIS, FRMAX_HYSTERESIS);
    int exitA = FRComputeExitAngle(enterA, hyst);
    int deb = FRReadPrefInt(CFSTR(FRKEY_DEBOUNCE_MS), FRDEF_DEBOUNCE_MS, FRMIN_DEBOUNCE_MS, FRMAX_DEBOUNCE_MS);
    return [NSString stringWithFormat:FRLoc(
        @"横屏 ≥ %d° · 竖屏 ≤ %d° · 防抖 %d ms",
        @"Landscape ≥ %d° · Portrait ≤ %d° · Debounce %d ms",
        @"Альбом ≥ %d° · Портрет ≤ %d° · Задержка %d мс"),
        enterA, exitA, deb];
}

- (id)buildAttentionButtonSpecifier {
    id btn = FRMakeSpec(
        FRLoc(@"前往开启「注视感知功能」", @"Open Attention Aware Settings", @"Включить «Распознавание внимания»"),
        self, NULL, NULL, kFRButtonCell, @"FR_SPEC_ATTENTION_BTN");
    FRSetButtonAction(btn, @selector(openAttentionSettings:));
    return btn;
}

- (id)buildSliderSpecWithID:(NSString *)ident min:(int)minV max:(int)maxV def:(int)defV
                        set:(SEL)setSel get:(SEL)getSel {
    id slider = FRMakeSpec(@"", self, setSel, getSel, kFRSliderCell, ident);
    if (slider) {
        FRSpecSetProp(slider, @(minV), @"min");
        FRSpecSetProp(slider, @(maxV), @"max");
        FRSpecSetProp(slider, @(defV), @"default");
        FRSpecSetProp(slider, @NO, @"showValue");
        FRSpecSetProp(slider, @YES, @"isContinuous");
    }
    return slider;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *arr = [NSMutableArray array];

        // 1. 总开关与运行状态
        id mainGrp = FRMakeGroupSpec(
            @"FR_GRP_MAIN",
            FRLoc(@"核心开关与状态", @"Status", @"Статус"),
            FRLoc(@"竖排锁定时自动停用，锁屏与息屏不采样。",
                  @"Passive when Portrait Lock is on; pauses when locked or screen off.",
                  @"Неактивно при блокировке ориентации и выключенном экране."));
        if (mainGrp) [arr addObject:mainGrp];

        id enableSpec = FRMakeSpec(
            FRLoc(@"启用随脸旋转", @"Enable FaceRotate", @"Включить FaceRotate"),
            self, @selector(setEnabled:specifier:), @selector(getEnabled:),
            kFRSwitchCell, @"FR_SPEC_ENABLED");
        if (enableSpec) {
            FRSpecSetProp(enableSpec, @YES, @"default");
            [arr addObject:enableSpec];
        }

        id statusSpec = FRMakeSpec(
            FRLoc(@"运行状态", @"Status", @"Статус"),
            self, NULL, @selector(getStatusText:),
            kFRTitleValueCell, @"FR_SPEC_STATUS");
        if (statusSpec) [arr addObject:statusSpec];

        if (_showingAttentionBtn) {
            id attnBtn = [self buildAttentionButtonSpecifier];
            if (attnBtn) [arr addObject:attnBtn];
        }

        id sampleSpec = FRMakeSpec(
            FRLoc(@"最近感知", @"Last Detection", @"Последний опрос"),
            self, NULL, @selector(getLastSampleText:),
            kFRTitleValueCell, @"FR_SPEC_SAMPLE");
        if (sampleSpec) [arr addObject:sampleSpec];

        // 2. 应用例外
        id blkGrp = FRMakeGroupSpec(
            @"FR_GRP_BLACKLIST",
            FRLoc(@"应用例外", @"App Exceptions", @"Исключения"),
            FRLoc(@"黑名单应用始终使用系统重力旋转。",
                  @"Blacklisted apps always use native gravity rotation.",
                  @"Выбранные приложения всегда используют обычный датчик."));
        if (blkGrp) [arr addObject:blkGrp];

        id blkSpec = FRMakeSpec(
            FRLoc(@"应用黑名单", @"App Blacklist", @"Чёрный список"),
            self, NULL, @selector(getBlacklistCountText:),
            kFRTitleValueCell, @"FR_SPEC_BLACKLIST");
        if (blkSpec) [arr addObject:blkSpec];

        // 3. 检测参数
        id tuneGrp = FRMakeGroupSpec(
            @"FR_GRP_TUNING",
            FRLoc(@"检测参数", @"Detection Tuning", @"Параметры опроса"),
            [self tuningFooterText]);
        if (tuneGrp) [arr addObject:tuneGrp];

        id enterValSpec = FRMakeSpec(
            FRLoc(@"横屏触发角度", @"Landscape Trigger Angle", @"Угол входа в альбом"),
            self, NULL, @selector(getEnterAngleText:),
            kFRTitleValueCell, @"FR_SPEC_ENTER_VAL");
        if (enterValSpec) [arr addObject:enterValSpec];

        id enterSlider = [self buildSliderSpecWithID:@"FR_SPEC_ENTER_SLIDER"
                                                 min:FRMIN_ENTER_ANGLE max:FRMAX_ENTER_ANGLE def:FRDEF_ENTER_ANGLE
                                                 set:@selector(setEnterAngleValue:specifier:)
                                                 get:@selector(getEnterAngleValue:)];
        if (enterSlider) [arr addObject:enterSlider];

        id hystValSpec = FRMakeSpec(
            FRLoc(@"退回竖屏滞回", @"Hysteresis Margin", @"Гистерезис возврата"),
            self, NULL, @selector(getHysteresisText:),
            kFRTitleValueCell, @"FR_SPEC_HYST_VAL");
        if (hystValSpec) [arr addObject:hystValSpec];

        id hystSlider = [self buildSliderSpecWithID:@"FR_SPEC_HYST_SLIDER"
                                                min:FRMIN_HYSTERESIS max:FRMAX_HYSTERESIS def:FRDEF_HYSTERESIS
                                                set:@selector(setHysteresisValue:specifier:)
                                                get:@selector(getHysteresisValue:)];
        if (hystSlider) [arr addObject:hystSlider];

        id debValSpec = FRMakeSpec(
            FRLoc(@"采样防抖延迟", @"Debounce Delay", @"Задержка опроса"),
            self, NULL, @selector(getDebounceText:),
            kFRTitleValueCell, @"FR_SPEC_DEBOUNCE_VAL");
        if (debValSpec) [arr addObject:debValSpec];

        id debSlider = [self buildSliderSpecWithID:@"FR_SPEC_DEBOUNCE_SLIDER"
                                               min:FRMIN_DEBOUNCE_MS max:FRMAX_DEBOUNCE_MS def:FRDEF_DEBOUNCE_MS
                                               set:@selector(setDebounceValue:specifier:)
                                               get:@selector(getDebounceValue:)];
        if (debSlider) [arr addObject:debSlider];

        id resetBtn = FRMakeSpec(
            FRLoc(@"恢复默认参数", @"Reset Defaults", @"Сбросить параметры"),
            self, NULL, NULL, kFRButtonCell, @"FR_SPEC_RESET_BTN");
        if (resetBtn) {
            FRSetButtonAction(resetBtn, @selector(confirmResetDefaults:));
            [arr addObject:resetBtn];
        }

        // 4. 更多
        const char *logPath = jbroot("/tmp/facerotate.log");
        NSString *moreFooter = [NSString stringWithFormat:FRLoc(
            @"面部姿态仅在内存中计算，不落盘、不上传。日志路径：%s",
            @"Face pose is processed in memory only. Log path: %s",
            @"Положение лица обрабатывается только в памяти. Лог: %s"),
            logPath ?: "/tmp/facerotate.log"];
        id moreGrp = FRMakeGroupSpec(@"FR_GRP_MORE", FRLoc(@"更多", @"More", @"Дополнительно"), moreFooter);
        if (moreGrp) [arr addObject:moreGrp];

        id debugSpec = FRMakeSpec(
            FRLoc(@"调试日志", @"Debug Log", @"Журнал отладки"),
            self, @selector(setDebugLog:specifier:), @selector(getDebugLog:),
            kFRSwitchCell, @"FR_SPEC_DEBUG");
        if (debugSpec) {
            FRSpecSetProp(debugSpec, @NO, @"default");
            [arr addObject:debugSpec];
        }

        id langSpec = FRMakeSpec(
            FRLoc(@"语言", @"Language", @"Язык"),
            self, NULL, @selector(getLanguageValue:),
            kFRTitleValueCell, @"FR_SPEC_LANG");
        if (langSpec) [arr addObject:langSpec];

        id aboutSpec = FRMakeSpec(
            FRLoc(@"关于", @"About", @"О твике"),
            self, NULL, @selector(getAboutValue:),
            kFRTitleValueCell, @"FR_SPEC_ABOUT");
        if (aboutSpec) [arr addObject:aboutSpec];

        _specifiers = [arr copy];
    }
    return _specifiers;
}

#pragma mark - Specifier Getters & Setters

- (id)getEnabled:(id)spec {
    return @(FRReadPrefBool(CFSTR(FRKEY_ENABLED), FRDEF_ENABLED != 0));
}

- (void)setEnabled:(id)val specifier:(id)spec {
    FRWritePrefValue(CFSTR(FRKEY_ENABLED), [val boolValue] ? kCFBooleanTrue : kCFBooleanFalse);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(120 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf refreshLiveTelemetryIfChanged];
    });
}

- (id)getDebugLog:(id)spec {
    return @(FRReadPrefBool(CFSTR(FRKEY_DEBUG_LOG), FRDEF_DEBUG_LOG != 0));
}

- (void)setDebugLog:(id)val specifier:(id)spec {
    FRWritePrefValue(CFSTR(FRKEY_DEBUG_LOG), [val boolValue] ? kCFBooleanTrue : kCFBooleanFalse);
}

- (id)getStatusText:(id)spec {
    return FRFormatRuntimeStatus(_lastStateBits);
}

- (id)getLastSampleText:(id)spec {
    return FRFormatLastSample(_lastSamplePacked);
}

- (id)getBlacklistCountText:(id)spec {
    NSUInteger n = FRReadBlacklistCount();
    return [NSString stringWithFormat:FRLoc(@"%lu 个应用", @"%lu apps", @"%lu прил."), (unsigned long)n];
}

// 实时局部刷新数值行与检测参数组 Footer（避免 reloadData 打断 UISlider 拖动）
- (void)refreshTuningRowID:(NSString *)valSpecID text:(NSString *)text {
    UITableView *tv = [self respondsToSelector:@selector(table)] ? [self table] : nil;
    id valSpec = [self specifierForID:valSpecID];
    if (!tv || !valSpec) return;

    NSIndexPath *ip = [self indexPathForSpecifier:valSpec];
    if (!ip) return;

    UITableViewCell *cell = [tv cellForRowAtIndexPath:ip];
    if (cell && cell.detailTextLabel) {
        cell.detailTextLabel.text = text;
        [cell setNeedsLayout];
    }
    NSString *footer = [self tuningFooterText];
    id grpSpec = [self specifierForID:@"FR_GRP_TUNING"];
    if (grpSpec) FRSpecSetProp(grpSpec, footer, @"footerText");
    UITableViewHeaderFooterView *fv = [tv footerViewForSection:ip.section];
    if (fv && fv.textLabel) {
        fv.textLabel.text = footer;
        [fv setNeedsLayout];
    }
}

- (void)applySteppedPref:(CFStringRef)key raw:(double)raw min:(int)lo max:(int)hi
                    step:(int)step def:(int)defV rowID:(NSString *)rowID fmt:(NSString *)fmt {
    int oldV = FRReadPrefInt(key, defV, lo, hi);
    int newV = FRRoundStepInt(raw, lo, hi, step);
    if (newV != oldV) {
        FRWritePrefValue(key, (__bridge CFNumberRef)@(newV));
    }
    [self refreshTuningRowID:rowID text:[NSString stringWithFormat:fmt, newV]];
}

- (id)getEnterAngleValue:(id)spec {
    return @(FRReadPrefInt(CFSTR(FRKEY_ENTER_ANGLE), FRDEF_ENTER_ANGLE, FRMIN_ENTER_ANGLE, FRMAX_ENTER_ANGLE));
}

- (id)getEnterAngleText:(id)spec {
    int v = FRReadPrefInt(CFSTR(FRKEY_ENTER_ANGLE), FRDEF_ENTER_ANGLE, FRMIN_ENTER_ANGLE, FRMAX_ENTER_ANGLE);
    return [NSString stringWithFormat:@"%d°", v];
}

- (void)setEnterAngleValue:(id)val specifier:(id)spec {
    [self applySteppedPref:CFSTR(FRKEY_ENTER_ANGLE) raw:[val doubleValue]
                       min:FRMIN_ENTER_ANGLE max:FRMAX_ENTER_ANGLE step:FRSTEP_ENTER_ANGLE def:FRDEF_ENTER_ANGLE
                     rowID:@"FR_SPEC_ENTER_VAL" fmt:@"%d°"];
}

- (id)getHysteresisValue:(id)spec {
    return @(FRReadPrefInt(CFSTR(FRKEY_HYSTERESIS), FRDEF_HYSTERESIS, FRMIN_HYSTERESIS, FRMAX_HYSTERESIS));
}

- (id)getHysteresisText:(id)spec {
    int v = FRReadPrefInt(CFSTR(FRKEY_HYSTERESIS), FRDEF_HYSTERESIS, FRMIN_HYSTERESIS, FRMAX_HYSTERESIS);
    return [NSString stringWithFormat:@"%d°", v];
}

- (void)setHysteresisValue:(id)val specifier:(id)spec {
    [self applySteppedPref:CFSTR(FRKEY_HYSTERESIS) raw:[val doubleValue]
                       min:FRMIN_HYSTERESIS max:FRMAX_HYSTERESIS step:FRSTEP_HYSTERESIS def:FRDEF_HYSTERESIS
                     rowID:@"FR_SPEC_HYST_VAL" fmt:@"%d°"];
}

- (id)getDebounceValue:(id)spec {
    return @(FRReadPrefInt(CFSTR(FRKEY_DEBOUNCE_MS), FRDEF_DEBOUNCE_MS, FRMIN_DEBOUNCE_MS, FRMAX_DEBOUNCE_MS));
}

- (id)getDebounceText:(id)spec {
    int v = FRReadPrefInt(CFSTR(FRKEY_DEBOUNCE_MS), FRDEF_DEBOUNCE_MS, FRMIN_DEBOUNCE_MS, FRMAX_DEBOUNCE_MS);
    return [NSString stringWithFormat:@"%d ms", v];
}

- (void)setDebounceValue:(id)val specifier:(id)spec {
    [self applySteppedPref:CFSTR(FRKEY_DEBOUNCE_MS) raw:[val doubleValue]
                       min:FRMIN_DEBOUNCE_MS max:FRMAX_DEBOUNCE_MS step:FRSTEP_DEBOUNCE_MS def:FRDEF_DEBOUNCE_MS
                     rowID:@"FR_SPEC_DEBOUNCE_VAL" fmt:@"%d ms"];
}

- (id)getLanguageValue:(id)spec {
    return FRCurrentLangDisplayName();
}

- (id)getAboutValue:(id)spec {
    return @FR_VERSION;
}

#pragma mark - Actions

- (void)openAttentionSettings:(id)spec {
    FROpenAttentionSettings();
}

- (void)confirmResetDefaults:(id)spec {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:FRLoc(@"恢复默认参数？", @"Reset Parameters?", @"Сбросить параметры?")
                         message:FRLoc(@"检测参数将恢复默认，不影响黑名单与语言。",
                                       @"Resets detection parameters to defaults. Blacklist and language are kept.",
                                       @"Сбросит параметры опроса по умолчанию. Чёрный список и язык сохранятся.")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:FRLoc(@"取消", @"Cancel", @"Отмена")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:FRLoc(@"恢复默认", @"Reset", @"Сбросить")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *act) {
        FRResetTuningDefaults();
        [weakSelf reloadSpecifiers];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentAboutAlert {
    NSString *msg = FRLoc(
        @"版本 " @FR_VERSION @"\n\n通过 TrueDepth 红外传感器识别人脸朝向，在竖排锁定关闭时自动对齐屏幕方向。无脸、遮挡或超时自动回退原生重力。",
        @"Version " @FR_VERSION @"\n\nAligns screen orientation to your face via the TrueDepth infrared sensor when Portrait Lock is off. Falls back to native gravity on timeout or obstruction.",
        @"Версия " @FR_VERSION @"\n\nПоворачивает экран по положению лица через ИК-датчик TrueDepth, когда блокировка ориентации выключена. При таймауте откатывается к обычному датчику.");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:FRLoc(@"关于随脸旋转", @"About FaceRotate", @"О FaceRotate")
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:FRLoc(@"好", @"OK", @"ОК") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UITableView Customization

- (void)onSliderTouchUp:(UISlider *)slider {
    int snapped = 0;
    if (slider.tag == 1) {
        snapped = FRRoundStepInt(slider.value, FRMIN_ENTER_ANGLE, FRMAX_ENTER_ANGLE, FRSTEP_ENTER_ANGLE);
    } else if (slider.tag == 2) {
        snapped = FRRoundStepInt(slider.value, FRMIN_HYSTERESIS, FRMAX_HYSTERESIS, FRSTEP_HYSTERESIS);
    } else if (slider.tag == 3) {
        snapped = FRRoundStepInt(slider.value, FRMIN_DEBOUNCE_MS, FRMAX_DEBOUNCE_MS, FRSTEP_DEBOUNCE_MS);
    } else {
        return;
    }
    [slider setValue:(float)snapped animated:YES];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    IMP superImp = FRSuperIMP([self class], _cmd);
    UITableViewCell *cell = superImp
        ? ((UITableViewCell *(*)(id, SEL, id, id))superImp)(self, _cmd, tableView, indexPath)
        : nil;
    if (!cell) return nil;

    id sp = [self specifierAtIndexPath:indexPath];
    NSString *ident = FRSpecIdent(sp);

    if ([ident isEqualToString:@"FR_SPEC_BLACKLIST"] ||
        [ident isEqualToString:@"FR_SPEC_LANG"] ||
        [ident isEqualToString:@"FR_SPEC_ABOUT"]) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if ([ident isEqualToString:@"FR_SPEC_ATTENTION_BTN"]) {
        cell.textLabel.textColor = [UIColor systemOrangeColor];
    } else if ([ident isEqualToString:@"FR_SPEC_RESET_BTN"]) {
        cell.textLabel.textColor = [UIColor systemRedColor];
    } else if ([ident isEqualToString:@"FR_SPEC_STATUS"]) {
        cell.detailTextLabel.textColor = FRStatusDetailColor(_lastStateBits);
    } else if ([ident isEqualToString:@"FR_SPEC_ENTER_SLIDER"] ||
               [ident isEqualToString:@"FR_SPEC_HYST_SLIDER"] ||
               [ident isEqualToString:@"FR_SPEC_DEBOUNCE_SLIDER"]) {
        if ([cell respondsToSelector:@selector(control)]) {
            id ctrl = ((id (*)(id, SEL))objc_msgSend)(cell, @selector(control));
            if ([ctrl isKindOfClass:[UISlider class]]) {
                UISlider *slider = (UISlider *)ctrl;
                if ([ident isEqualToString:@"FR_SPEC_ENTER_SLIDER"]) slider.tag = 1;
                else if ([ident isEqualToString:@"FR_SPEC_HYST_SLIDER"]) slider.tag = 2;
                else slider.tag = 3;
                UIControlEvents ev = UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel;
                [slider removeTarget:self action:@selector(onSliderTouchUp:) forControlEvents:ev];
                [slider addTarget:self action:@selector(onSliderTouchUp:) forControlEvents:ev];
            }
        }
    }

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    id sp = [self specifierAtIndexPath:indexPath];
    NSString *ident = FRSpecIdent(sp);

    if ([ident isEqualToString:@"FR_SPEC_BLACKLIST"]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        FRAppListController *vc = [[FRAppListController alloc] init];
        __weak typeof(self) weakSelf = self;
        vc.onBlacklistChanged = ^(NSUInteger count) {
            [weakSelf reloadSpecifierID:@"FR_SPEC_BLACKLIST" animated:NO];
        };
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    if ([ident isEqualToString:@"FR_SPEC_LANG"]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        __weak typeof(self) weakSelf = self;
        FRPresentLanguagePicker(self, cell, ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            s->_renderedLangCode = FRResolvedLangCode();
            [s updateLocalizedTitle];
            [s reloadSpecifiers];
        });
        return;
    }

    if ([ident isEqualToString:@"FR_SPEC_ABOUT"]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        [self presentAboutAlert];
        return;
    }

    IMP superImp = FRSuperIMP([self class], _cmd);
    if (superImp) {
        ((void (*)(id, SEL, id, id))superImp)(self, _cmd, tableView, indexPath);
    }
}

@end
