//
//  DiscoveryWorker.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "TemporaryHost.h"

@interface DiscoveryWorker : NSOperation

/// NO for the probe of a host found through mDNS: that copy doesn't know the
/// user's settings for the host (e.g. its OS) and must not overwrite the saved
/// host. The host's own worker saves it once it's in discovery. Default YES.
@property (nonatomic) BOOL savesHost;

- (id) initWithHost:(TemporaryHost*)host
           uniqueId:(NSString*)uniqueId
     onHostChanged:(void (^)(TemporaryHost*))onHostChanged;
- (void) discoverHost;
- (TemporaryHost*) getHost;

@end
