/*
 * FxSound Linux - ARM64 / portable DSP runtime test.
 *
 * This test exercises the real upstream DfxDsp engine without any audio
 * hardware or PipeWire server. It verifies the 32-bit float stereo 48 kHz
 * path used by the Linux daemon, engine lifetime, preset loading and
 * processing stability.
 */
#include "DfxDsp.h"

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <iostream>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr int kSampleRate = 48000;
constexpr int kChannels = 2;

int g_failures = 0;

void check(bool condition, const std::string& label)
{
    if (condition) {
        std::cout << "PASS: " << label << "\n";
    } else {
        ++g_failures;
        std::cerr << "FAIL: " << label << "\n";
    }
}

std::vector<float> makeStereoSignal(int frames, double leftHz, double rightHz,
                                    float leftAmp, float rightAmp)
{
    std::vector<float> audio(static_cast<size_t>(frames) * kChannels);
    for (int n = 0; n < frames; ++n) {
        const double t = static_cast<double>(n) / kSampleRate;
        audio[static_cast<size_t>(n) * 2] =
            static_cast<float>(leftAmp * std::sin(2.0 * kPi * leftHz * t));
        audio[static_cast<size_t>(n) * 2 + 1] =
            static_cast<float>(rightAmp * std::sin(2.0 * kPi * rightHz * t));
    }
    return audio;
}

int processBlock(DfxDsp& dsp, std::vector<float>& audio, int frames, int offsetFrames)
{
    float* ptr = audio.data() + static_cast<size_t>(offsetFrames) * kChannels;
    return dsp.processAudio(reinterpret_cast<short int*>(ptr),
                            reinterpret_cast<short int*>(ptr),
                            frames, 0);
}

bool allFinite(const std::vector<float>& audio)
{
    return std::all_of(audio.begin(), audio.end(),
                       [](float v) { return std::isfinite(v); });
}

double peakAbs(const std::vector<float>& audio)
{
    double peak = 0.0;
    for (float v : audio)
        peak = std::max(peak, std::abs(static_cast<double>(v)));
    return peak;
}

void resetEffects(DfxDsp& dsp)
{
    for (int e = static_cast<int>(DfxDsp::Fidelity);
         e < static_cast<int>(DfxDsp::NumEffects); ++e) {
        dsp.setEffectValue(static_cast<DfxDsp::Effect>(e), 0.0f);
    }
}

} // namespace

int main(int argc, char** argv)
{
    std::cout << "FxSound DfxDsp runtime test: 32-bit float, stereo, "
              << kSampleRate << " Hz\n";

    // 1. Engine construction/initialization/destruction.
    bool lifecycle_ok = true;
    for (int i = 0; i < 16; ++i) {
        DfxDsp dsp;
        if (dsp.setSignalFormat(32, kChannels, kSampleRate, 32) != 0)
            lifecycle_ok = false;
        dsp.powerOn(i % 2 == 0);
    }
    check(lifecycle_ok, "engine init/destroy repeated 16 times");

    // 2. Real 48 kHz stereo float32 processing in the daemon block cadence.
    DfxDsp dsp;
    check(dsp.setSignalFormat(32, kChannels, kSampleRate, 32) == 0,
          "setSignalFormat(32-bit float, 2 channels, 48000 Hz, 32 valid bits)");
    dsp.powerOn(true);
    dsp.eqOn(false);
    resetEffects(dsp);
    dsp.setNormalization(0.0f);
    dsp.setVolumeLeveling(0.0f);
    dsp.setMasterGain(0.0f);
    dsp.setBalance(0.0f);
    dsp.setFilterQ(1.0f);

    constexpr int kBlockFrames = 480; // 10 ms at 48 kHz
    constexpr int kBlocks = 100;      // 1 second of audio
    auto stereo = makeStereoSignal(kBlockFrames * kBlocks, 440.0, 1000.0, 0.08f, 0.05f);

    bool blocks_ok = true;
    for (int block = 0; block < kBlocks; ++block) {
        if (processBlock(dsp, stereo, kBlockFrames, block * kBlockFrames) != 0)
            blocks_ok = false;
    }
    check(blocks_ok, "48 kHz in-place stereo processing for 100 x 480 frames");
    check(allFinite(stereo), "processed float32 output has no NaN/Inf");
    check(peakAbs(stereo) > 1.0e-7, "processed float32 output is non-silent");

    double left_energy = 0.0;
    double right_energy = 0.0;
    bool channels_differ = false;
    for (size_t i = 0; i < stereo.size() / kChannels; ++i) {
        const float l = stereo[i * 2];
        const float r = stereo[i * 2 + 1];
        left_energy += static_cast<double>(l) * l;
        right_energy += static_cast<double>(r) * r;
        if (l != r)
            channels_differ = true;
    }
    check(left_energy > 0.0 && right_energy > 0.0,
          "both stereo channels carry signal");
    check(channels_differ, "stereo channels remain independent");

    // 3. Original factory presets and all supported EQ band counts.
    fs::path preset_dir = (argc > 1) ? fs::path(argv[1])
                                     : fs::path("linux/factory-presets");
    std::vector<fs::path> presets;
    std::error_code ec;
    if (fs::is_directory(preset_dir, ec)) {
        for (const auto& entry : fs::directory_iterator(preset_dir, ec)) {
            if (entry.is_regular_file() && entry.path().extension() == ".fac")
                presets.push_back(entry.path());
        }
    }
    std::sort(presets.begin(), presets.end());
    check(presets.size() >= 13,
          "factory presets found in " + preset_dir.string() + " (" +
              std::to_string(presets.size()) + ")");

    DfxDsp preset_dsp;
    check(preset_dsp.setSignalFormat(32, kChannels, kSampleRate, 32) == 0,
          "preset engine setSignalFormat");
    preset_dsp.setNumBands(10);
    preset_dsp.powerOn(true);

    for (const auto& path : presets) {
        const std::string name = path.filename().string();
        const int load_rc = preset_dsp.loadPreset(fs::absolute(path).wstring());
        check(load_rc == 0, "loadPreset " + name);
        if (load_rc != 0)
            continue;

        // Mirror the daemon's apply_preset() path.
        for (int e = static_cast<int>(DfxDsp::Fidelity);
             e < static_cast<int>(DfxDsp::NumEffects); ++e) {
            const auto effect = static_cast<DfxDsp::Effect>(e);
            preset_dsp.setEffectValue(effect, preset_dsp.getEffectValue(effect) * 10.0f);
        }
        for (int band = 0; band < preset_dsp.getNumEqBands(); ++band) {
            preset_dsp.setEqBandFrequency(band, preset_dsp.getEqBandFrequency(band));
            preset_dsp.setEqBandBoostCut(band, preset_dsp.getEqBandBoostCut(band));
        }

        auto audio = makeStereoSignal(960, 440.0, 1000.0, 0.05f, 0.05f);
        const int rc = processBlock(preset_dsp, audio, 960, 0);
        check(rc == 0 && allFinite(audio) && peakAbs(audio) > 1.0e-7,
              "process preset " + name + " (finite, non-silent)");
    }

    for (int bands : {5, 10, 15, 20, 31}) {
        preset_dsp.setNumBands(bands);
        auto audio = makeStereoSignal(kBlockFrames, 440.0, 1000.0, 0.05f, 0.05f);
        const int rc = processBlock(preset_dsp, audio, kBlockFrames, 0);
        check(preset_dsp.getNumEqBands() == bands && rc == 0 && allFinite(audio),
              "EQ band mode " + std::to_string(bands) + " processes at 48 kHz");
    }

    // 4. Power off/on must also stay finite without any audio device.
    preset_dsp.powerOn(false);
    {
        auto audio = makeStereoSignal(kBlockFrames, 440.0, 1000.0, 0.05f, 0.05f);
        const int rc = processBlock(preset_dsp, audio, kBlockFrames, 0);
        check(rc == 0 && allFinite(audio), "power-off bypass processing is finite");
    }
    preset_dsp.powerOn(true);
    {
        auto audio = makeStereoSignal(kBlockFrames, 440.0, 1000.0, 0.05f, 0.05f);
        const int rc = processBlock(preset_dsp, audio, kBlockFrames, 0);
        check(rc == 0 && allFinite(audio) && peakAbs(audio) > 1.0e-7,
              "power-on processing is finite and non-silent");
    }

    std::cout << "DfxDsp runtime test: "
              << (g_failures == 0 ? "ALL PASS" : "FAILURES") << " (" << g_failures
              << " failed)\n";
    return g_failures == 0 ? 0 : 1;
}
