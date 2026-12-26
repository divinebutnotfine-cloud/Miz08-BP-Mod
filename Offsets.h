#pragma once
#include <cstdint>

namespace Miz08BPOffsets {
    // Static RVAs relative to the main 8BallPool Mach-O binary (_dyld_get_image_header(0))
    // Leave at 0x0 to boot automatically into Demo Prediction Mode for UI/Stream-Hide testing.
    constexpr uintptr_t GameManagerPtr  = 0x0; // Global GameManager* / SharedInstance*
    constexpr uintptr_t TablePtr        = 0x0; // GameManager -> Table*
    constexpr uintptr_t CuePtr          = 0x0; // GameManager -> VisualCue*

    // Cue & Aim State (double or float depending on build — set kCoordsAreDouble below)
    constexpr uintptr_t CueAngle        = 0x0; // Cue aim angle in radians
    constexpr uintptr_t IsAiming        = 0x0; // bool: true when it's your turn and aiming
    constexpr uintptr_t SpinOffset      = 0x0; // Optional cue spin vector

    // Table & Ball Array
    constexpr uintptr_t BallsArrayPtr   = 0x0; // Table -> Ball* array / std::vector data ptr
    constexpr uintptr_t BallsCount      = 0x0; // int32: number of balls (usually 16)
    constexpr uintptr_t BallPosX        = 0x0; // Ball -> X coordinate in table space
    constexpr uintptr_t BallPosY        = 0x0; // Ball -> Y coordinate in table space
    constexpr uintptr_t BallState       = 0x0; // int32: 1 = on table, 2 = pocketed
    constexpr uintptr_t BallNumber      = 0x0; // int32: 0 = cue ball, 1-15 = object balls

    // Table coordinate bounds (Miniclip standard table space is centered around 0,0)
    constexpr double kTableHalfWidth    = 127.0;
    constexpr double kTableHalfHeight   = 63.5;
    constexpr double kBallRadius        = 3.8005;

    // Set true if 8 Ball Pool stores ball/cue physics in 64-bit double (standard in Miniclip engine)
    constexpr bool kCoordsAreDouble     = true;
}
