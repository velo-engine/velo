// Android's Back button. sokol_app.h ends the activity on AKEYCODE_BACK, so when the game handles Back itself
// (Config.escape_quits = false) Velo reads the input queue with its own callback: Back is recorded for the game
// (it becomes a press of Key.escape) and every other event goes to sokol as before. Included after sokol_app.h
// in the same translation unit, so its internals are visible.
#if defined(__ANDROID__)
#include <jni.h>
#include <android/input.h>
#include <android/looper.h>
#include <android/native_activity.h>

static int velo__back_pressed = 0;

static int velo__android_input_cb(int fd, int events, void* data) {
	(void)fd;
	(void)data;
	AInputQueue* queue = _sapp.android.current.input;
	if ((events & ALOOPER_EVENT_INPUT) == 0 || queue == NULL) return 1;
	AInputEvent* event = NULL;
	while (AInputQueue_getEvent(queue, &event) >= 0) {
		if (AInputQueue_preDispatchEvent(queue, event) != 0) continue;
		int32_t handled = 0;
		if (AInputEvent_getType(event) == AINPUT_EVENT_TYPE_KEY && AKeyEvent_getKeyCode(event) == AKEYCODE_BACK) {
			if (AKeyEvent_getAction(event) == AKEY_EVENT_ACTION_UP
				&& (AKeyEvent_getFlags(event) & AKEY_EVENT_FLAG_CANCELED) == 0) {
				velo__back_pressed = 1;
			}
			handled = 1;
		} else if (_sapp_android_touch_event(event) || _sapp_android_key_event(event)) {
			handled = 1;
		}
		AInputQueue_finishEvent(queue, event, handled);
	}
	return 1;
}

// Call every frame on the render thread: sokol attaches its own callback again whenever Android hands it a new
// input queue. Returns 1 once per Back press.
static int velo_android_take_back_key(void) {
	if (_sapp.android.current.input != NULL) {
		// Android ignores attachLooper on a queue already attached to this looper: detach first to swap callbacks
		AInputQueue_detachLooper(_sapp.android.current.input);
		AInputQueue_attachLooper(_sapp.android.current.input, _sapp.android.looper, ALOOPER_POLL_CALLBACK,
			velo__android_input_cb, NULL);
	}
	int pressed = velo__back_pressed;
	velo__back_pressed = 0;
	return pressed;
}

// Back on the game's first screen: go to the home screen, keeping the activity (Android's own behaviour).
static void velo_android_to_home(const void* native_activity) {
	const ANativeActivity* act = (const ANativeActivity*)native_activity;
	if (act == NULL || act->vm == NULL) return;
	JavaVM* vm = act->vm;
	JNIEnv* env = NULL;
	if ((*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_6) != JNI_OK) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) return;
	}
	jclass cls = (*env)->GetObjectClass(env, act->clazz);
	jmethodID m = (*env)->GetMethodID(env, cls, "moveTaskToBack", "(Z)Z");
	if (m != NULL) (*env)->CallBooleanMethod(env, act->clazz, m, JNI_TRUE);
	if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
	(*env)->DeleteLocalRef(env, cls);
}
#endif
