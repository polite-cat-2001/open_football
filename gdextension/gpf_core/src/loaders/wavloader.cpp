// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "wavloader.hpp"

#include "base/log.hpp"
#include "base/vfs.hpp"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>

namespace blunted {

  WAVLoader::WAVLoader() : Loader<SoundBuffer>() {
  }

  WAVLoader::~WAVLoader() {
  }

  // load file into resource from GpfVfs memory buffer
  void WAVLoader::Load(std::string filename, blunted::IntrusivePtr < Resource <SoundBuffer> > resource) {
    std::vector<uint8_t> fileBytes;
    if (!GetVfs().read_file(filename, fileBytes)) {
      Log(e_FatalError, "WAVLoader", "Load", "Could not load " + filename + ": file not found");
      return;
    }

    // Standard RIFF/WAVE header is 44 bytes (12 + 8 + 16 + 8).
    if (fileBytes.size() < 44) {
      Log(e_FatalError, "WAVLoader", "Load", "Could not load " + filename + ": file too small");
      return;
    }

    const uint8_t *p = fileBytes.data();
    // Skip 12-byte RIFF header, check 8-byte "fmt " chunk header at offset 12
    if (p[12] != 'f' || p[13] != 'm' || p[14] != 't' || p[15] != ' ') {
      Log(e_FatalError, "WAVLoader", "Load", "Could not load " + filename + ": format information header incorrect");
      return;
    }

    // AudioFormat (offset 20..21) must be 1 (PCM)
    if (p[20] != 1 || p[21] != 0) {
      Log(e_FatalError, "WAVLoader", "Load", "Could not load " + filename + ": not PCM");
      return;
    }

    const int channels = (static_cast<int>(p[23]) << 8) | static_cast<int>(p[22]);
    const unsigned int frequency = (static_cast<unsigned int>(p[27]) << 24) |
                                   (static_cast<unsigned int>(p[26]) << 16) |
                                   (static_cast<unsigned int>(p[25]) << 8) |
                                   static_cast<unsigned int>(p[24]);
    const int bits = (static_cast<int>(p[35]) << 8) | static_cast<int>(p[34]);

    if (p[36] != 'd' || p[37] != 'a' || p[38] != 't' || p[39] != 'a') {
      Log(e_FatalError, "WAVLoader", "Load", "Could not load " + filename + ": data chunk not found");
      return;
    }

    const std::size_t maxBuf = 1024 * 1024 * 4;
    const std::size_t payloadSize = std::min(fileBytes.size() - 44, maxBuf);

    WavData *data = new WavData();
    data->data = new unsigned char[payloadSize];
    if (payloadSize > 0) {
      std::memcpy(data->data, p + 44, payloadSize);
    }
    data->size = static_cast<int>(payloadSize);
    data->channels = channels;
    data->bits = bits;
    data->frequency = frequency;

    resource->GetResource()->SetData(data);
  }

}
