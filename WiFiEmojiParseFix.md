# WiFi 名称 Emoji 显示异常问题分析与修复

## 问题现象

在 `_parseConfiguredWiFiListData` 方法中，当 WiFi 名称包含 emoji 表情时，展示的是类似 "AAA" 这种不完整的名称，丢失了 emoji 及其后面的字符。

## 根因分析

### 核心问题：`replaceNoUtf8:` 方法错误处理了 4 字节 UTF-8 序列

```objc
NSData *jsonData = [EZIoTBLENetworking replaceNoUtf8:jsonRawData];
```

**这行代码是问题根源。**

Emoji 字符在 UTF-8 中使用 **4 字节编码**（leading byte 范围 `0xF0-0xF4`），例如：
- 😀 (U+1F600) → `F0 9F 98 80`
- 🏠 (U+1F3E0) → `F0 9F 8F A0`

如果 `replaceNoUtf8:` 实现中只识别了 1-3 字节的 UTF-8 序列，将 `0xF0-0xF4` 开头的合法 4 字节序列误判为"非法 UTF-8 字节"并替换/删除，就会导致：
1. Emoji 被截断或移除
2. JSON 字符串在 emoji 位置被破坏
3. 后续 JSON 解析失败或字段值不完整

### 次要问题：`len` 字段的字节序

```objc
int type = 0, len = 0;
[[data subdataWithRange:NSMakeRange(1, 2)] getBytes:&len length:2];
```

`len` 声明为 `int`（4 字节），但只读取了 2 字节。如果设备使用大端序(Big-Endian)发送，而 iOS (Little-Endian) 直接读取，会导致长度值错误，进而截取的 JSON 数据不完整。

### 次要问题：截断修复逻辑不够健壮

当 JSON 解析失败时的回退逻辑：
```objc
NSRange lastBraceRange = [newStr rangeOfString:@"}" options:NSBackwardsSearch];
```
在 emoji 被损坏后查找 `}`，可能找到错误位置，导致截断了有效内容。

## 修复方案

详见 `EZIoTBLENetworking+WiFiFix.m` 文件中的具体实现。
