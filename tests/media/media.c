/* Smoke test (scripts/smoke_test.sh): decode the video and audio of tests/media/test.mp4 through Media Foundation. */
#define COBJMACROS
#include <windows.h>
#include <stdio.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
/* Decode every video and audio sample of a file through Media Foundation (winedmo demuxer, winegstreamer decoders). */
static int read_all(IMFSourceReader *reader, DWORD stream, const GUID *subtype, const GUID *major) {
    IMFMediaType *type; HRESULT hr; int n = 0;
    MFCreateMediaType(&type);
    IMFMediaType_SetGUID(type, &MF_MT_MAJOR_TYPE, major);
    IMFMediaType_SetGUID(type, &MF_MT_SUBTYPE, subtype);
    hr = IMFSourceReader_SetCurrentMediaType(reader, stream, NULL, type);
    IMFMediaType_Release(type);
    if (FAILED(hr)) { printf("SetCurrentMediaType %s %#lx\n", major == &MFMediaType_Video ? "video" : "audio", hr); return -1; }
    for (;;) {
        DWORD idx, flags = 0; LONGLONG ts; IMFSample *sample = NULL;
        hr = IMFSourceReader_ReadSample(reader, stream, 0, &idx, &flags, &ts, &sample);
        if (FAILED(hr)) { printf("ReadSample %#lx\n", hr); return -1; }
        if (sample) { n++; IMFSample_Release(sample); }
        if (flags & (MF_SOURCE_READERF_ENDOFSTREAM | MF_SOURCE_READERF_ERROR)) break;
    }
    return n;
}
int wmain(int argc, WCHAR **argv) {
    IMFSourceReader *reader; HRESULT hr; int video, audio;
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    MFStartup(MF_VERSION, 0);
    if (FAILED(hr = MFCreateSourceReaderFromURL(argv[1], NULL, &reader))) { printf("MFCreateSourceReaderFromURL %#lx\nMEDIA FAIL\n", hr); return 1; }
    video = read_all(reader, MF_SOURCE_READER_FIRST_VIDEO_STREAM, &MFVideoFormat_NV12, &MFMediaType_Video);
    IMFSourceReader_SetCurrentPosition(reader, &GUID_NULL, &(PROPVARIANT){ .vt = VT_I8 });
    audio = read_all(reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, &MFAudioFormat_PCM, &MFMediaType_Audio);
    printf("video frames %d, audio samples %d\nMEDIA %s\n", video, audio, video > 0 && audio > 0 ? "OK" : "FAIL");
    return video > 0 && audio > 0 ? 0 : 1;
}
