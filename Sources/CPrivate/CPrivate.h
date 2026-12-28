// Interfaces missing from the public SDK: IOReport (power, core frequency) and NVMe SMART.
// Declarations adapted from Stats, MIT License, Copyright (c) 2019 Serhiy Mytrovtsiy.
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>

typedef struct IOReportSubscription *IOReportSubscriptionRef;

CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group, CFStringRef subgroup, uint64_t c, uint64_t d, uint64_t e);
IOReportSubscriptionRef IOReportCreateSubscription(void *a, CFMutableDictionaryRef channels, CFMutableDictionaryRef *subscribed, uint64_t d, CFTypeRef e);
CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef subscription, CFMutableDictionaryRef channels, CFTypeRef c);
CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef from, CFDictionaryRef to, CFTypeRef c);
CFStringRef IOReportChannelGetChannelName(CFDictionaryRef channel);
CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef channel);
int32_t IOReportStateGetCount(CFDictionaryRef channel);
CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef channel, int32_t index);
int64_t IOReportStateGetResidency(CFDictionaryRef channel, int32_t index);
int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef channel, int32_t index);

struct nvme_smart_log {
    UInt8 critical_warning;
    UInt8 temperature[2];
    UInt8 avail_spare;
    UInt8 spare_thresh;
    UInt8 percent_used;
    UInt8 rsvd6[26];
    UInt8 data_units_read[16];
    UInt8 data_units_written[16];
    UInt8 host_reads[16];
    UInt8 host_writes[16];
    UInt8 ctrl_busy_time[16];
    UInt32 power_cycles[4];
    UInt32 power_on_hours[4];
    UInt32 unsafe_shutdowns[4];
    UInt32 media_errors[4];
    UInt8 rest[320];
};

typedef struct IONVMeSMARTInterface {
    IUNKNOWN_C_GUTS;
    UInt16 version;
    UInt16 revision;
    IOReturn (*SMARTReadData)(void *interface, struct nvme_smart_log *data);
} IONVMeSMARTInterface;

#ifdef __OBJC__
#import <AppKit/AppKit.h>

// Shows a Touch Bar of an app that is not in front.
@interface NSTouchBar (KeepUpPrivate)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)bar systemTrayItemIdentifier:(NSTouchBarItemIdentifier)identifier;
+ (void)dismissSystemModalTouchBar:(NSTouchBar *)bar;
@end
#endif

// One finger on a trackpad, as MultitouchSupport reports it. Positions go from 0 to 1, the
// origin is the lower left corner.
struct MTTouch {
    int32_t frame;
    double time;
    int32_t identifier;
    int32_t state;  // 3 and 4 while the finger is on the surface
    int32_t finger;
    int32_t hand;
    float x, y;
    float velocityX, velocityY;
    float size;
    int32_t pressure;
    float angle, majorAxis, minorAxis;
    float absolute[4];
    int32_t reserved[2];
    float density;
};
typedef int (*MTFrameCallback)(void *device, const struct MTTouch *touches, int32_t count, double time, int32_t frame);

#ifdef __OBJC__
// KeyboardBrightnessClient of CoreBrightness.
@protocol KeyboardLightClient
- (NSArray<NSNumber *> *)copyKeyboardBacklightIDs;
- (BOOL)isKeyboardBuiltIn:(unsigned long long)keyboard;
- (float)brightnessForKeyboard:(unsigned long long)keyboard;
- (BOOL)setBrightness:(float)value forKeyboard:(unsigned long long)keyboard;
@end
#endif
