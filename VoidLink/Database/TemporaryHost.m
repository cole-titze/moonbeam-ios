//
//  TemporaryHost.m
//  Moonlight
//
//  Created by Cameron Gutman on 12/1/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2024.8.3
//  Copyright © 2024 True砖家 @ Bilibili. All rights reserved.
//

#import "TemporaryHost.h"
#import "TemporaryApp.h"
#import "Utils.h"

@implementation TemporaryHost {
    NSMutableSet<NSString *> *_activeAddressPool;
}

- (id) init {
    self = [super init];
    self.appList = [[NSMutableSet alloc] init];
    _activeAddressPool = [NSMutableSet set];
    self.currentGame = @"0";
    self.state = StateUnknown;
    
    return self;
}

- (BOOL) isSunshineHost {
    return self.hostProtocol == HostProtocolSunshine;
}

- (unsigned short) remoteDesktopPort {
    if (self.port > 0 && self.port <= 65535) {
        return (unsigned short)self.port;
    }
    return self.hostProtocol == HostProtocolRDP ? 3389 : 5900;
}

- (id) initFromHost:(Host*)host {
    self = [self init];
    
    self.address = host.address;
    
    NSSet *classes = [NSSet setWithObjects: [NSMutableSet class], [NSString class], nil];
    NSError *error = nil;
    if (host.activeAddressPool) {
        NSSet<NSString *> *savedAddresses = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes
                                                                              fromData:host.activeAddressPool
                                                                                 error:&error];
        if (savedAddresses) {
            [_activeAddressPool unionSet:savedAddresses];
        }
    }

    self.externalAddress = host.externalAddress;
    self.localAddress = host.localAddress;
    self.ipv6Address = host.ipv6Address;
    if(!(host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"])) self.mac = host.mac; // try to fix invalid mac happens in some cases
    self.name = host.name;
    self.uuid = host.uuid;
    self.controllerNavigationHighlightedAppID = host.controllerNavigationHighlightedAppID;
    self.serverCodecModeSupport = host.serverCodecModeSupport;
    self.hostProtocol = (HostProtocol)host.hostProtocol;
    self.port = host.port;
    self.hostOS = (HostOS)host.hostOS;
    self.serverCert = host.serverCert;
    
    // Older clients stored a non-URL-escaped IPv6 string. Try to detect that and fix it up.
    if (![self.ipv6Address containsString:@"["]) {
        self.ipv6Address = [Utils addressAndPortToAddressPortString:self.ipv6Address port:47989];
    }
    
    // Ensure we don't use a stale cached pair state if we haven't pinned the cert yet
    self.pairState = host.serverCert ? [host.pairState intValue] : PairStateUnpaired;
    
    NSMutableSet *appList = [[NSMutableSet alloc] init];

    for (App* app in host.appList) {
        TemporaryApp *tempApp = [[TemporaryApp alloc] initFromApp:app withTempHost:self];
        [appList addObject:tempApp];
    }
    
    self.appList = appList;
    
    return self;
}

- (void)rememberAddress:(NSString *)address {
    if (address.length > 0) {
        @synchronized (_activeAddressPool) {
            [_activeAddressPool addObject:address];
        }
    }
}

- (NSSet<NSString *> *)addressPoolSnapshot {
    @synchronized (_activeAddressPool) {
        return [_activeAddressPool copy];
    }
}

- (NSSet<NSString *> *)addressPoolDisplaySnapshot {
    NSMutableSet<NSString *> *visible = [NSMutableSet set];
    for (NSString *address in [self addressPoolSnapshot]) {
        NSString *ip = [Utils addressPortStringToAddress:address];
        if (ip.length > 0) [visible addObject:ip.lowercaseString];
    }
    return [visible copy];
}

- (BOOL)isActiveAddress:(NSString *)address {
    NSString *active = self.activeAddress;
    if (active.length == 0 || address.length == 0) return NO;
    NSString *activeHost = [Utils addressPortStringToAddress:active];
    NSString *candidateHost = [Utils addressPortStringToAddress:address];
    return activeHost.length > 0 && candidateHost.length > 0 &&
        [activeHost caseInsensitiveCompare:candidateHost] == NSOrderedSame;
}

- (void)updateAddressPoolAdding:(NSSet<NSString *> *)added removing:(NSSet<NSString *> *)removed {
    @synchronized (_activeAddressPool) {
        NSMutableSet<NSString *> *removedIPs = [NSMutableSet set];
        for (NSString *address in removed) {
            NSString *ip = [Utils addressPortStringToAddress:address];
            if (ip.length > 0) [removedIPs addObject:ip.lowercaseString];
        }
        for (NSString *address in [_activeAddressPool copy]) {
            NSString *ip = [Utils addressPortStringToAddress:address];
            if (ip.length > 0 && [removedIPs containsObject:ip.lowercaseString] && ![self isActiveAddress:address]) {
                [_activeAddressPool removeObject:address];
            }
        }
        [_activeAddressPool unionSet:added];
        if (self.activeAddress.length > 0) [_activeAddressPool addObject:self.activeAddress];
    }
}

- (void) propagateChangesToParent:(Host*)parentHost { // update persisted host data
    // Avoid overwriting existing data with nil if
    // we don't have everything populated in the temporary
    // host.
    if (self.address != nil) {
        parentHost.address = self.address;
    }
    if (self.externalAddress != nil) {
        parentHost.externalAddress = self.externalAddress;
    }
    if (self.localAddress != nil) {
        parentHost.localAddress = self.localAddress;
    }
    if (self.ipv6Address != nil) {
        parentHost.ipv6Address = self.ipv6Address;
    }
    
    [self rememberAddress:self.activeAddress];
    NSSet<NSString *> *addresses = [self addressPoolSnapshot];
    if (addresses.count > 0) {
        NSError *error;
        NSData *archivedAddresses = [NSKeyedArchiver archivedDataWithRootObject:[addresses mutableCopy]
                                                        requiringSecureCoding:YES error:&error];
        if (archivedAddresses) {
            parentHost.activeAddressPool = archivedAddresses;
        }
    }

    // try to fix invalid mac happens in some cases
    // (this has been linked to a crash when adding a host)
    if (!(self.mac == nil || [self.mac isEqualToString:@"00:00:00:00:00:00"])) parentHost.mac = self.mac;
    if (self.serverCert != nil) {
        parentHost.serverCert = self.serverCert;
    }
    parentHost.name = self.name;
    parentHost.uuid = self.uuid;
    parentHost.controllerNavigationHighlightedAppID = self.controllerNavigationHighlightedAppID;
    parentHost.serverCodecModeSupport = self.serverCodecModeSupport;
    parentHost.hostProtocol = self.hostProtocol;
    parentHost.port = self.port;
    parentHost.hostOS = self.hostOS;
    parentHost.pairState = [NSNumber numberWithInt:self.pairState];
}

- (NSComparisonResult)compareName:(TemporaryHost *)other {
    return [self.name caseInsensitiveCompare:other.name];
}

- (NSUInteger)hash {
    return [self.uuid hash];
}

- (BOOL)isEqual:(id)object {
    if (self == object) {
        return YES;
    }
    
    if (![object isKindOfClass:[self class]]) {
        return NO;
    }
    
    return [self.uuid isEqualToString:((Host*)object).uuid];
}

@end
