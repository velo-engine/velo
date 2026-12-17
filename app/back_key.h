// Android's Back button. sokol_app.h ends the activity on AKEYCODE_BACK, so when the game handles Back itself
// (Config.escape_quits = false) Velo reads the input queue with its own callback: Back is recorded for the game
// (it becomes a press of Key.escape) and every other event goes to sokol as before. Only the prototypes are here;
// back_key_impl.h has the code.
#if defined(__ANDROID__)
static int velo_android_take_back_key(void);
static void velo_android_to_home(const void* native_activity);
#endif
