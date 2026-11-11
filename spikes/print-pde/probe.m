// Probe: Laedt macOS ein Drittanbieter-PDE (Print Dialog Extension)? Das Plugin protokolliert nur Aufrufe.
#import <Cocoa/Cocoa.h>
#import <PrintCore/PDEPluginInterface.h>
#import <PrintCore/PMPrintingDialogExtensions.h>

static void MFLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1,2);
static void MFLog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"%@ [pid %d %@] %@\n", [NSDate date], getpid(),
                      [[NSProcessInfo processInfo] processName], s];
    NSLog(@"MeinFaxPDE %@", s);                                  // Unified Log: funktioniert auch in Sandbox-Prozessen
    FILE *f = fopen("/tmp/meinfax-pde.log", "a");
    if (f) { fputs(line.UTF8String, f); fclose(f); }
}

@interface MFPanel : NSObject <PDEPanel>
@property (strong) NSView *view;
@property (strong) NSTextField *number;
@property (weak) id<PDEPlugInCallbackProtocol> host;
@end

@implementation MFPanel
- (instancetype)initWithHost:(id<PDEPlugInCallbackProtocol>)host {
    if ((self = [super init])) {
        _host = host;
        _view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 440, 200)];
        NSTextField *label = [NSTextField labelWithString:@"Faxnummer"];
        label.frame = NSMakeRect(20, 150, 100, 20);
        _number = [[NSTextField alloc] initWithFrame:NSMakeRect(130, 148, 260, 24)];
        [_view addSubview:label]; [_view addSubview:_number];
    }
    return self;
}
- (void)willShow { MFLog(@"panel willShow"); }
- (BOOL)shouldHide { MFLog(@"panel shouldHide"); return YES; }
- (BOOL)saveValuesAndReturnError:(NSError **)error {
    MFLog(@"panel saveValues number=%@", _number.stringValue);
    PMPrintSettings s = [_host printSettings];
    if (s) {
        OSStatus st = PMPrintSettingsSetValue(s, CFSTR("meinfax.number"), (__bridge CFTypeRef)_number.stringValue, kPMUnlocked);
        MFLog(@"PMPrintSettingsSetValue status=%d", (int)st);
    }
    return YES;
}
- (BOOL)restoreValuesAndReturnError:(NSError **)error { MFLog(@"panel restoreValues"); return YES; }
- (void)PPDOptionKeyValueDidChange:(NSString *)option ppdChoice:(NSString *)choice {}
- (NSView *)panelView { return _view; }
- (NSString *)panelName { return @"Mein Fax"; }
- (NSString *)panelKind { return @"de.meinfax.probe.PanelKind"; }
- (NSDictionary<NSString *, NSString *> *)summaryInfo { return @{@"Faxnummer": _number.stringValue ?: @""}; }
- (BOOL)shouldPrint { MFLog(@"panel shouldPrint"); return YES; }
- (void)printWindowWillClose:(BOOL)userCanceled { MFLog(@"printWindowWillClose cancel=%d", userCanceled); }
@end

@interface MFPlugin : NSObject <PDEPlugIn>
@end

@implementation MFPlugin
+ (void)load { MFLog(@"bundle +load"); }
- (instancetype)initWithBundle:(NSBundle *)theBundle {
    MFLog(@"plugin initWithBundle %@", theBundle.bundlePath);
    return [super init];
}
- (NSArray<id<PDEPanel>> *)PDEPanelsForType:(NSString *)pdeType withHostInfo:(id<PDEPlugInCallbackProtocol>)host {
    MFLog(@"PDEPanelsForType %@", pdeType);
    if (![pdeType isEqualToString:(__bridge NSString *)kGeneralPrintDialogTypeIDStr]) return @[];
    return @[[[MFPanel alloc] initWithHost:host]];
}
@end
