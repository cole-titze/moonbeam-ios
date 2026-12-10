//
//  SafeTimer.swift
//  Moonbeam
//
//  Created by True砖家 on 2025/9/9.
//  Copyright © 2025 True砖家@Bilibili. All rights reserved.
//

import Foundation
import QuartzCore

@objc(SafeTimer)
final class SafeTimer: NSObject {
    private var timer: DispatchSourceTimer?
    private let timerQueue: DispatchQueue       // private serial queue
    private let timerQueueKey = DispatchSpecificKey<UInt8>()
    private let userHandler: () -> Void
    private let interval: TimeInterval
    private let delay: TimeInterval

    private var shouldRunHandler: Bool = false  // logical pause/resume (the timer keeps ticking)
    private var isCleaned: Bool = false         // clean() has run
    @objc private(set) var remainingMinimumRunCount: Int = 0
    private var shouldCleanAfterMinimumRuns: Bool = false

    @objc init(interval: TimeInterval = 1.0,
         delay: TimeInterval = 0,
         queueLabel: String = "com.example.safetimer",
         handler: @escaping () -> Void) {
        
        self.interval = interval
        self.delay = delay
        self.userHandler = handler
        self.timerQueue = DispatchQueue(label: queueLabel)
        self.timerQueue.setSpecific(key: timerQueueKey, value: 1)
        
        super.init()

        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(deadline: .now() + delay, repeating: interval)

        t.setEventHandler { [weak self] in
            guard let self = self, !self.isCleaned else { return }
            if !self.shouldRunHandler { return }
            self.userHandler()
            if self.remainingMinimumRunCount > 0 {
                self.remainingMinimumRunCount -= 1
            }
            if self.shouldCleanAfterMinimumRuns && self.remainingMinimumRunCount == 0 {
                self.cleanOnTimerQueue(force: true)
            }
        }

        t.resume()  // resume once up front; pausing is logical, which avoids unbalanced suspend/resume
        self.timer = t
    }

    deinit {
        cleanForDeinit()
    }

    /// Starts running the handler on each tick.
    @objc func start() {
        timerQueue.async { [weak self] in
            guard let self = self, !self.isCleaned else { return }
            self.shouldRunHandler = true
        }
    }

    /// Stops running the handler (the timer keeps ticking).
    @objc func pause() {
        timerQueue.async { [weak self] in
            guard let self = self, !self.isCleaned else { return }
            self.shouldRunHandler = false
        }
    }

    /// Reschedules the next tick and starts running the handler.
    @objc func restart() {
        restart(minimumRunCount: 1)
    }

    /// Reschedules the next tick, and makes sure the handler runs at least
    /// minimumRunCount times before a clean() takes effect.
    @objc(restartWithMinimumRunCount:)
    func restart(minimumRunCount: Int = 1) {
        timerQueue.async { [weak self] in
            guard let self = self, let t = self.timer, !self.isCleaned else { return }
            self.remainingMinimumRunCount = max(0, minimumRunCount)
            self.shouldCleanAfterMinimumRuns = false
            t.schedule(deadline: .now() + self.delay, repeating: self.interval)
            self.shouldRunHandler = true
        }
    }
    
    @objc func isRunning() -> Bool {
        if DispatchQueue.getSpecific(key: timerQueueKey) != nil {
            return shouldRunHandler
        }

        return timerQueue.sync {
            shouldRunHandler && !isCleaned
        }
    }

    /// Cancels the timer for good. If restart(minimumRunCount:) hasn't run its
    /// minimum yet, the cleanup waits until it has.
    @objc func clean() {
        if DispatchQueue.getSpecific(key: timerQueueKey) != nil {
            cleanOnTimerQueue()
            return
        }

        // Run synchronously on timerQueue so already-queued events finish (or are skipped) first.
        timerQueue.sync {
            cleanOnTimerQueue()
        }
    }

    private func cleanForDeinit() {
        if DispatchQueue.getSpecific(key: timerQueueKey) != nil {
            cleanOnTimerQueue(force: true)
            return
        }

        timerQueue.sync {
            cleanOnTimerQueue(force: true)
        }
    }

    private func cleanOnTimerQueue(force: Bool = false) {
        guard !isCleaned else { return }
        if !force && shouldRunHandler && remainingMinimumRunCount > 0 {
            shouldCleanAfterMinimumRuns = true
            return
        }

        isCleaned = true
        shouldRunHandler = false
        remainingMinimumRunCount = 0
        shouldCleanAfterMinimumRuns = false

        if let t = timer {
            t.setEventHandler {}
            t.cancel()
            timer = nil
        }
    }
}
