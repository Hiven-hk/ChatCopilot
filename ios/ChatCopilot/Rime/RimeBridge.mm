#import "RimeBridge.h"
#import "rime_api.h"

#include <string.h>

@interface RimeBridge () {
    RimeApi *_api;
    RimeSessionId _session;
    BOOL _setupDone;
}
@property (nonatomic, readwrite) BOOL isReady;
@property (nonatomic, readwrite, copy, nullable) NSString *lastError;
@end

@implementation RimeBridge

+ (instancetype)shared {
    static RimeBridge *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[RimeBridge alloc] init];
    });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _api = rime_get_api();
        _session = 0;
        _isReady = NO;
    }
    return self;
}

- (BOOL)startWithSharedDataDir:(NSString *)shared userDataDir:(NSString *)user {
    if (self.isReady) { return YES; }
    if (_api == NULL) {
        self.lastError = @"librime 符号未加载";
        return NO;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:user withIntermediateDirectories:YES attributes:nil error:nil];

    // 方案 id：万象方案包里是 wanxiang.schema.yaml（id=wanxiang），兼容旧包名 wanxiang-mini
    NSString *schemaId = @"wanxiang";
    if (![fm fileExistsAtPath:[shared stringByAppendingPathComponent:@"wanxiang.schema.yaml"]]) {
        if ([fm fileExistsAtPath:[shared stringByAppendingPathComponent:@"wanxiang-mini.schema.yaml"]]) {
            schemaId = @"wanxiang-mini";
        }
    }

    // 首次运行写入默认方案（只在没有 default.custom.yaml 时写）
    NSString *custom = [user stringByAppendingPathComponent:@"default.custom.yaml"];
    if (![fm fileExistsAtPath:custom]) {
        NSString *yaml = [NSString stringWithFormat:@"patch:%C  schema_list:%C    - schema: %@%C", (unichar)10, (unichar)10, schemaId, (unichar)10];
        [yaml writeToFile:custom atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }

    RimeTraits traits;
    memset(&traits, 0, sizeof(traits));
    RIME_STRUCT_INIT(RimeTraits, traits);
    traits.shared_data_dir = shared.UTF8String;
    traits.user_data_dir = user.UTF8String;
    traits.distribution_name = "ChatCopilot";
    traits.distribution_code_name = "ChatCopilot";
    traits.distribution_version = "0.5.0";
    traits.app_name = "rime.chatcopilot";
    traits.min_log_level = 2;
    traits.log_dir = user.UTF8String;

    if (!_setupDone) {
        _api->setup(&traits);
        _setupDone = YES;
    }
    _api->initialize(&traits);

    // 首次启动需要部署（把 yaml 词库编译成 bin），会阻塞
    if (_api->start_maintenance(True)) {
        _api->join_maintenance_thread();
    }

    _session = _api->create_session();
    if (_session == 0) {
        self.lastError = @"create_session 失败（部署未完成或方案缺失）";
        return NO;
    }
    _api->select_schema(_session, schemaId.UTF8String);
    self.isReady = YES;
    return YES;
}

- (NSArray<NSString *> *)probePinyin:(NSString *)pinyin {
    if (!self.isReady || _session == 0 || _api == NULL) { return @[]; }
    _api->clear_composition(_session);
    for (NSUInteger i = 0; i < pinyin.length; i++) {
        unichar c = [pinyin characterAtIndex:i];
        if (c < 32 || c > 126) { continue; }
        _api->process_key(_session, (int)c, 0);
    }

    RIME_STRUCT(RimeContext, ctx);
    if (!_api->get_context(_session, &ctx)) {
        _api->clear_composition(_session);
        return @[];
    }
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    int n = ctx.menu.num_candidates;
    for (int i = 0; i < n && i < 10; i++) {
        const char *t = ctx.menu.candidates[i].text;
        if (t != NULL) {
            NSString *s = [NSString stringWithUTF8String:t];
            if (s.length > 0) { [out addObject:s]; }
        }
    }
    _api->free_context(&ctx);
    _api->clear_composition(_session);
    return out;
}

@end
