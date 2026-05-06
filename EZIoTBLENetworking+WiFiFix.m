/**
 * WiFi 名称 Emoji 显示修复
 *
 * 问题根因：replaceNoUtf8: 方法未正确处理 4 字节 UTF-8 序列（emoji），
 * 导致 emoji 字符被错误移除或截断，使 JSON 解析后的 WiFi 名称不完整。
 */

#pragma mark - 修复方案 1：修正 replaceNoUtf8: 方法

/**
 * 修正后的 replaceNoUtf8: 实现
 * 正确识别 1-4 字节 UTF-8 序列，仅移除真正非法的字节
 */
+ (NSData *)replaceNoUtf8:(NSData *)data {
    if (!data || data.length == 0) {
        return data;
    }
    
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    NSMutableData *result = [NSMutableData dataWithCapacity:length];
    
    NSUInteger i = 0;
    while (i < length) {
        uint8_t byte = bytes[i];
        NSUInteger seqLen = 0;
        
        if ((byte & 0x80) == 0x00) {
            // 1 字节: 0xxxxxxx (U+0000 - U+007F)
            seqLen = 1;
        } else if ((byte & 0xE0) == 0xC0) {
            // 2 字节: 110xxxxx (U+0080 - U+07FF)
            seqLen = 2;
        } else if ((byte & 0xF0) == 0xE0) {
            // 3 字节: 1110xxxx (U+0800 - U+FFFF)
            seqLen = 3;
        } else if ((byte & 0xF8) == 0xF0) {
            // 4 字节: 11110xxx (U+10000 - U+10FFFF) ← emoji 在这里
            seqLen = 4;
        } else {
            // 非法 leading byte，跳过
            i++;
            continue;
        }
        
        // 验证后续字节是否都是合法的 continuation byte (10xxxxxx)
        BOOL valid = (i + seqLen <= length);
        if (valid) {
            for (NSUInteger j = 1; j < seqLen; j++) {
                if ((bytes[i + j] & 0xC0) != 0x80) {
                    valid = NO;
                    break;
                }
            }
        }
        
        if (valid) {
            [result appendBytes:&bytes[i] length:seqLen];
            i += seqLen;
        } else {
            // 序列不完整或后续字节非法，跳过当前字节
            i++;
        }
    }
    
    return [result copy];
}


#pragma mark - 修复方案 2：修正 _parseConfiguredWiFiListData 方法

/**
 * 修正后的 _parseConfiguredWiFiListData 方法
 * 
 * 主要改动：
 * 1. 修正 len 读取的字节序问题
 * 2. 改用安全的 UTF-8 清洗方法（保留 emoji）
 * 3. 优化截断修复逻辑
 */
- (void)_parseConfiguredWiFiListData:(NSData *)data peripheral:(EZIoTPeripheral *)p
{
    if (!data || data.length < 3) {
        !self.wifiConfiguredListBlock ?: self.wifiConfiguredListBlock(p, nil,
            [NSError errorWithDomain:@"com.eziot.ble" code:720103
                           userInfo:@{NSLocalizedFailureReasonErrorKey:@"已配置WiFi列表解析出错"}]);
        return;
    }
    
    uint8_t type = 0;
    uint16_t len = 0;  // 修复：使用 uint16_t 而非 int，精确匹配 2 字节长度字段
    [data getBytes:&type range:NSMakeRange(0, 1)];
    [data getBytes:&len range:NSMakeRange(1, 2)];
    // 如果设备端使用大端序，需要转换：
    // len = CFSwapInt16BigToHost(len);
    
    __weak typeof(self) weakSelf = self;
    if (type == 0x01 && (3 + len) <= (int)data.length)
    {
        NSError *err = nil;
        NSData *jsonRawData = [data subdataWithRange:NSMakeRange(3, len)];
        
        // 关键修复：使用能正确处理 4 字节 UTF-8（emoji）的清洗方法
        NSData *jsonData = [EZIoTBLENetworking replaceNoUtf8:jsonRawData];
        
        // 先尝试直接解析，如果 replaceNoUtf8 已修正则大多数情况下可直接成功
        id obj = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:&err];
        NSDictionary *dicRes = [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
        NSArray *array = nil;
        if (dicRes && dicRes[@"ap"]) {
            array = dicRes[@"ap"];
        }
        
        if (err || !array) {
            @try {
                err = nil;
                // 修复：使用 NSString 初始化时系统自动处理合法 UTF-8
                NSString *newStr = [[NSString alloc] initWithData:jsonRawData encoding:NSUTF8StringEncoding];
                
                if (!newStr) {
                    // 如果整体不是合法 UTF-8，使用有损转换保留可解析内容
                    newStr = [[NSString alloc] initWithData:jsonRawData encoding:NSASCIIStringEncoding];
                }
                
                if (newStr) {
                    // 修复：查找完整 JSON 结构的闭合，而非简单的最后一个 }
                    NSRange lastBraceRange = [newStr rangeOfString:@"}]}" options:NSBackwardsSearch];
                    if (lastBraceRange.location == NSNotFound) {
                        lastBraceRange = [newStr rangeOfString:@"}" options:NSBackwardsSearch];
                    }
                    if (lastBraceRange.location != NSNotFound) {
                        NSString *fixedStr = [newStr substringToIndex:NSMaxRange(lastBraceRange)];
                        NSData *fixedData = [fixedStr dataUsingEncoding:NSUTF8StringEncoding];
                        if (fixedData) {
                            obj = [NSJSONSerialization JSONObjectWithData:fixedData options:0 error:&err];
                            dicRes = [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
                            if (dicRes && dicRes[@"ap"]) {
                                array = dicRes[@"ap"];
                            } else {
                                array = [obj isKindOfClass:[NSArray class]] ? obj : nil;
                            }
                        }
                    }
                }
            } @catch (NSException *exception) {
            }
        }
        
        [self.taskMgr addSyncReceivedTask:EZBLE_BIZ_GET_CONFIGURED_WIFI_LIST
                                    block:^(NSDictionary *info, NSString *bizTypeIndex) {
            NSTimeInterval cost = [NSDate date].timeIntervalSince1970 * 1000 - weakSelf.wifiConfiguredStartTime;
            if (!err && array) {
                !weakSelf.wifiConfiguredListBlock ?: weakSelf.wifiConfiguredListBlock(p, array, nil);
            } else {
                !weakSelf.wifiConfiguredListBlock ?: weakSelf.wifiConfiguredListBlock(p, nil,
                    [NSError errorWithDomain:@"com.eziot.ble" code:720103
                                   userInfo:@{NSLocalizedFailureReasonErrorKey:@"已配置WiFi列表解析出错"}]);
            }
            [EZIoTDCLog logDelay:@{
                @"systemName": @"iot_ble_config_wifi",
                @"code": err ? @(err.code) : @0,
                @"costTime": @(cost),
                @"bizType": @(3),
                @"dev": p.devSerial ?: @"",
                @"pid": p.pid ?: @"unknown",
                @"deviceModel": p.deviceModel ?: @""
            }];
        }];
    }
    else
    {
        !self.wifiConfiguredListBlock ?: self.wifiConfiguredListBlock(p, nil,
            [NSError errorWithDomain:@"com.eziot.ble" code:720103
                           userInfo:@{NSLocalizedFailureReasonErrorKey:@"已配置WiFi列表解析出错"}]);
    }
}
