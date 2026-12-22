#include "imageloader.hpp"

namespace blunted {

  ImageLoader::ImageLoader() : Loader<Surface>() {}
  ImageLoader::~ImageLoader() {}

  void ImageLoader::Load(std::string, blunted::IntrusivePtr < Resource <Surface> >) {
    // No-op: Godot renders all textures; .ase material texture refs stay empty Surfaces.
  }

}
