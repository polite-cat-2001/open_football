#ifndef _HPP_LOADERS_IMAGE
#define _HPP_LOADERS_IMAGE

#include "defines.hpp"
#include "managers/resourcemanager.hpp"
#include "scene/resources/surface.hpp"

namespace blunted {

  class ImageLoader : public Loader<Surface> {

    public:
      ImageLoader();
      virtual ~ImageLoader();

      virtual void Load(std::string filename, blunted::IntrusivePtr < Resource <Surface> > resource);

  };

}

#endif
