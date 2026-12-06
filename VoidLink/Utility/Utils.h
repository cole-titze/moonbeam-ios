//
//  Utils.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@interface Utils : NSObject

typedef NS_ENUM(int, PairState) {
    PairStateUnknown,
    PairStateUnpaired,
    PairStatePaired
};

typedef NS_ENUM(int, State) {
    StateUnknown,
    StateOffline,
    StateOnline
};

// Which remote desktop protocol a saved host speaks. Stored in Core Data as
// Host.hostProtocol; 0 (Sunshine) is the default so existing hosts keep working.
typedef NS_ENUM(int16_t, HostProtocol) {
    HostProtocolSunshine = 0,
    HostProtocolVNC = 1,
    HostProtocolRDP = 2
};

// The host's OS, picked by the user for the card's badge (Sunshine doesn't
// report it). Stored in Core Data as Host.hostOS; 0 means not set.
typedef NS_ENUM(int16_t, HostOS) {
    HostOSNone = 0,
    HostOSMac = 1,
    HostOSLinux = 2,
    HostOSWindows = 3
};

FOUNDATION_EXPORT NSString *const deviceName;

+ (NSData*) randomBytes:(NSInteger)length;
+ (NSString*) bytesToHex:(NSData*)data;
+ (NSData*) hexToBytes:(NSString*) hex;
+ (void) addHelpOptionToDialog:(UIAlertController*)dialog;
+ (BOOL) isActiveNetworkVPN;
+ (BOOL) parseAddressPortString:(NSString*)addressPort address:(NSRange*)address port:(NSRange*)port;
+ (NSString*) addressPortStringToAddress:(NSString*)addressPort;
+ (unsigned short) addressPortStringToPort:(NSString*)addressPort;
+ (NSString*) addressAndPortToAddressPortString:(NSString*)address port:(unsigned short)port;
+ (bool)hdrSupported;


#if !TARGET_OS_TV
+ (void) launchUrl:(NSString*)urlString;
#endif

@end

@interface NSString (NSStringWithTrim)

- (NSString*) trim;

@end
