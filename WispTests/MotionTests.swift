import Testing
@testable import Wisp

struct MotionTests {
    @Test(arguments: WispMotion.allCases)
    func reduceMotionDisablesCustomAnimations(_ motion: WispMotion) {
        #expect(motion.animation(reduceMotion: false) != nil)
        #expect(motion.animation(reduceMotion: true) == nil)
    }
}
