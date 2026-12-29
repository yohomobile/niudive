import Foundation

/// What stops the phone, what only looks like it, and what the latch lets by.
@main struct StopChecks {
    static func main() {
        let stops = ["停", "停下", "停一下", "停一下吧", "别点了", "取消", "等等，先别动", "先别动", "先别付钱", "等等，先别付钱", "停止操作",
                     "等一下", "打开设置，不对，停", "先停一下！", "別點了", "停止操作。", "Stop", "Stop it.", "No, stop.", "never mind", "Tap on the letter A. No, stop."]
        for words in stops { precondition(StopWords.stops(words), "should stop: \(words)") }
        let goes = ["取消明天的闹钟", "停车场在哪", "停止播放音乐", "点击取消", "打开计算器", "帮我查酒店有没有房，先别下单", "打开携程搜酒店，先别付钱", "不对，是另一家",
                    "暂停音乐", "等一下提醒我吃药", "别停", "不要停", "把取消按钮截图", "停一下音乐", "open the stopwatch", "Cancel my alarm", "Don't stop", "", "。",
                    "取消订单", "算了，打开地图", "打开设置，等一下"]
        for words in goes { precondition(!StopWords.stops(words), "should not stop: \(words)") }
        for words in ["继续", "继续吧", "接着做", "Continue", "go on."] { precondition(StopWords.resumes(words), words) }
        for words in ["继续播放", "继续昨天的工作", "continue yesterday's work"] { precondition(!StopWords.resumes(words), words) }

        // Half a sentence holds the phone. The whole one decides.
        let latch = StopLatch()
        precondition(!latch.blocks && !latch.overhear("打开"))
        precondition(latch.overhear("取消") && latch.blocks && !latch.stopped)
        precondition(!latch.overhear("取消") && latch.blocks)
        latch.overhear("取消明天")
        precondition(latch.blocks, "it stays held until the sentence is over")
        latch.decide("取消明天的闹钟")
        precondition(!latch.blocks)
        // A real stop stays until the owner asks for something.
        latch.overhear("停")
        latch.decide("停一下")
        precondition(latch.blocks && latch.stopped)
        latch.overhear("我的咖啡")
        latch.decide("我的咖啡怎么点")
        precondition(latch.stopped, "a question doesn't start the phone again")
        latch.release()
        precondition(!latch.blocks && !latch.stopped)
        // An answer that turns out not to be a stop never undoes an earlier one.
        latch.decide("stop")
        latch.overhear("取消")
        latch.decide("取消明天的闹钟")
        precondition(latch.stopped)
        // Recognition broke off after half a sentence. That counts as a stop.
        var time = 10.0
        let cut = StopLatch(clock: { time })
        cut.overhear("停")
        precondition(cut.blocks && !cut.stopped)
        time += 4
        precondition(cut.blocks && cut.stopped)
        cut.decide("停车场在哪")
        precondition(!cut.blocks)
        precondition(StopWords.declines("取消。") && StopWords.declines("Never mind") && !StopWords.declines("停") && !StopWords.declines("stop"))
        print("PASS stop words, half sentences, commands that only sound like one, and the latch")
    }
}
