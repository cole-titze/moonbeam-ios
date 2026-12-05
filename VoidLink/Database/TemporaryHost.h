//
//  TemporaryHost.h
//  Moonlight
//
//  Created by Cameron Gutman on 12/1/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "Utils.h"
#import "Host+CoreDataClass.h"

@interface TemporaryHost : NSObject

@property (atomic) State state;
@property (atomic) PairState pairState;
@property (atomic, nullable, retain) NSString * activeAddress;
@property (atomic, nullable, retain) NSString * currentGame;
@property (atomic) unsigned short httpsPort;
@property (atomic) BOOL isNvidiaServerSoftware;

@property (atomic, nullable, retain) NSData *serverCert;
@property (atomic, nullable, retain) NSString *address;
@property (atomic, nullable, retain) NSString *externalAddress;
@property (atomic, nullable, retain) NSString *localAddress;
@property (atomic, nullable, retain) NSString *ipv6Address;
@property (atomic, nullable, retain) NSString *mac;
@property (atomic, nullable, retain) NSString *controllerNavigationHighlightedAppID;
@property (atomic)                   int serverCodecModeSupport;
@property (atomic)                   HostProtocol hostProtocol;
// Shown on the card's badge when set; the user picks it (Set OS).
@property (atomic)                   HostOS hostOS;
// TCP port for VNC/RDP hosts (0 = protocol default). Unused for Sunshine hosts.
@property (atomic)                   int port;
// True for hosts that use the Sunshine protocol (pairing, app list, serverinfo polling).
@property (atomic, readonly)         BOOL isSunshineHost;
// Port to connect to for VNC/RDP hosts, falling back to 5900 / 3389.
@property (atomic, readonly)         unsigned short remoteDesktopPort;

NS_ASSUME_NONNULL_BEGIN

@property (atomic, retain) NSString *name;
@property (atomic, retain) NSString *uuid;
@property (atomic, retain) NSSet *appList;
- (void)rememberAddress:(nullable NSString *)address;
- (NSSet<NSString *> *)addressPoolSnapshot;
// Addresses without ports, lowercased, for showing and editing in Host Settings.
- (NSSet<NSString *> *)addressPoolDisplaySnapshot;
// True if the address (with or without a port) is the host's current address.
- (BOOL)isActiveAddress:(NSString *)address NS_SWIFT_NAME(isActiveAddress(_:));
// Adds addresses and removes every saved address (any port) for the removed IPs.
// The current address is always kept.
- (void)updateAddressPoolAdding:(NSSet<NSString *> *)added removing:(NSSet<NSString *> *)removed NS_SWIFT_NAME(updateAddressPool(adding:removing:));

- (id) initFromHost:(Host*)host;

- (NSComparisonResult)compareName:(TemporaryHost *)other;

- (void) propagateChangesToParent:(Host*)host;

NS_ASSUME_NONNULL_END

@end
