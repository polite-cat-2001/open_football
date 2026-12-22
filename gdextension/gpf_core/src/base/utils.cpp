// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "utils.hpp"

#include "log.hpp"
#include "vfs.hpp"

#include "math/vector3.hpp"
#include "math/quaternion.hpp"

#include <sstream>

namespace blunted {

  s_treeentry::~s_treeentry() {
    if (subtree) {
      delete subtree;
      subtree = NULL;
    }
  }


  // ----- load .ase file into a tree

  s_tree *tree_load(const std::string asefile) {
    std::vector<uint8_t> bytes;
    if (!GetVfs().read_file(asefile, bytes)) {
      Log(e_FatalError, "tree_load", "", "could not open " + asefile);
      return NULL;
    }
    std::string content(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    std::istringstream datafile(content);
    return tree_readblock(datafile);
  }

  s_tree *tree_readblock(std::istream &datafile) {
    s_tree *content = new s_tree();

    bool quit = false;

    while (!datafile.eof() && quit == false) {
      char tmp[2048];
      datafile.getline(tmp, 2048);
      std::string line;
      line.assign(tmp);
      std::vector <std::string> tokens;

      // delete CR character, if it's there
      size_t ln = strlen(line.c_str()) - 1;
      if (ln > 0) {
        if (line.c_str()[ln] == '\r') line = line.substr(0, line.length() - 1);
      }

      line = stringchomp(line, '\t');
      line = stringchomp(line, ' ');
      tokenize(line, tokens, " \t");

      if (tokens.size() > 0) {
        if (tokens.at(0).compare("}") == 0) {
          quit = true;
        } else {
          s_treeentry *entry = new s_treeentry();
          if (tokens.at(0).substr(0, 1).compare("*") == 0) {
            entry->name = tokens.at(0).substr(1);
          } else {
            entry->name = tokens.at(0);
          }
          for (unsigned int i = 1; i < tokens.size(); i++) {
            entry->values.push_back(tokens.at(i));
          }

          if (tokens.at(tokens.size() - 1).compare("{") == 0) { // iterate
            entry->values.pop_back();
            entry->subtree = tree_readblock(datafile);
          }
          content->entries.push_back(entry);
        }
      }
    }

    return content;
  }


  // tree structure utility functions

  const s_treeentry *treeentry_find(const s_tree *tree, const std::string needle) {
    assert(tree);

    for (unsigned int i = 0; i < tree->entries.size(); i++) {
      assert(tree->entries.at(i));
      if (tree->entries.at(i)->name.compare(needle) == 0) return tree->entries.at(i);
    }
    return NULL;
  }

  const s_tree *tree_find(const s_tree *tree, const std::string needle) {
    //assert(tree);

    for (unsigned int i = 0; i < tree->entries.size(); i++) {
      assert(tree->entries.at(i));
      if (tree->entries.at(i)->name.compare(needle) == 0) {
        assert(tree->entries.at(i)->subtree);
        return tree->entries.at(i)->subtree;
      }
    }
    return NULL;
  }


  // string functions

  std::string stringchomp(std::string input, char chomp) {
    if (input.find_first_not_of(chomp) < input.length()) return (input.substr(input.find_first_not_of(chomp)));
    return "";
  }

  // tokenizer code from oopweb.com
  void tokenize(const std::string& str, std::vector<std::string> &tokens, const std::string &delimiters) {
    // Skip delimiters at beginning.
    std::string::size_type lastPos = str.find_first_not_of(delimiters, 0);
    // Find first "non-delimiter".
    std::string::size_type pos = str.find_first_of(delimiters, lastPos);

    while (std::string::npos != pos || std::string::npos != lastPos) {
      // Found a token, add it to the vector.
      tokens.push_back(str.substr(lastPos, pos - lastPos));
      // Skip delimiters.  Note the "not_of"
      lastPos = str.find_first_not_of(delimiters, pos);
      // Find next "non-delimiter"
      pos = str.find_first_of(delimiters, lastPos);
    }
  }

  std::string StripString(const std::string &input) {
    std::string result;
    for (unsigned int i = 0; i < input.size(); i++) {
      if (isalnum(input[i])) result += input[i];
    }
    return result;
  }

  std::string file_to_string(std::string filename) {
    std::vector<uint8_t> bytes;
    if (!GetVfs().read_file(filename, bytes)) {
      Log(e_FatalError, "utils", "file_to_vector", "file not found or empty: " + filename);
    }

    std::string raw(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    std::istringstream file(raw);
    char line[1024];
    std::string source;
    while (file.getline(line, 1024)) {
      source.append(line);
    }

    // remove possible windows CR
    source.erase( std::remove(source.begin(), source.end(), '\r'), source.end() );

    return source;
  }

  void file_to_vector(std::string filename, std::vector<std::string> &destination) {
    std::vector<uint8_t> bytes;
    if (!GetVfs().read_file(filename, bytes)) {
      Log(e_FatalError, "utils", "file_to_vector", "file not found or empty: " + filename);
    }

    std::string raw(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    std::istringstream file(raw);
    char line[32767];
    while (file.getline(line, 32767)) {
      std::string line_str;
      line_str.assign(line);
      // remove possible windows CR
      line_str.erase( std::remove(line_str.begin(), line_str.end(), '\r'), line_str.end() );
      destination.push_back(line_str);
    }
  }

  std::string get_file_name(const std::string &filename) {
    std::string chompedFilename = filename.substr(filename.find_last_of("\\") + 1);
    chompedFilename = chompedFilename.substr(filename.find_last_of("/") + 1);
    return chompedFilename;
  }

  std::string get_file_extension(const std::string &filename) {
    return filename.substr(filename.find_last_of(".") + 1);
  }

  std::string int_to_str(int i) {
    std::string i_str;
    char i_c[16];
    snprintf(i_c, 16, "%i", i);
    i_str.assign(i_c);
    return i_str;
  }

  std::string real_to_str(real r) {
    std::string r_str;
    char r_c[32];
    snprintf(r_c, 32, "%f", r);
    r_str.assign(r_c);
    return r_str;
  }

  std::string GetStringFromVector(const Vector3 &vec) {
    std::string tmp;
    tmp = "";
    char tmpC[1000];
    sprintf(tmpC, "%f, %f, %f", vec.coords[0], vec.coords[1], vec.coords[2]);
    tmp.assign(tmpC);
    return tmp;
  }

  Vector3 GetVectorFromString(const std::string &vecString) {
    if (vecString.compare("") == 0) {
      printf("vectorfromstring warning, no value\n");
      return Vector3(0.0f);
    }
    std::vector<std::string> tokenizedString;
    std::string delimiter = ",";
    tokenize(vecString, tokenizedString, delimiter);
    assert(tokenizedString.size() > 0);
    assert(tokenizedString.size() <= 3);
    Vector3 vector;
    vector.coords[0] = atof(tokenizedString.at(0).c_str());
    if (tokenizedString.size() > 1) vector.coords[1] = atof(tokenizedString.at(1).c_str());
    if (tokenizedString.size() > 2) vector.coords[2] = atof(tokenizedString.at(2).c_str());
    return vector;
  }

  Quaternion GetQuaternionFromString(const std::string &quatString) {
    std::vector<std::string> tokenizedString;
    std::string delimiter = ",";
    tokenize(quatString, tokenizedString, delimiter);
    assert(tokenizedString.size() == 4);
    radian angle;
    Vector3 vector;
    angle = atof(tokenizedString.at(0).c_str()) / 360.0 * 2.0 * pi;
    vector.coords[0] = atof(tokenizedString.at(1).c_str());
    vector.coords[1] = atof(tokenizedString.at(2).c_str());
    vector.coords[2] = atof(tokenizedString.at(3).c_str());
    Quaternion quaternion;
    quaternion.SetAngleAxis(angle, vector);
    return quaternion;
  }

  void trim(std::string &s) {
    auto is_space = [](unsigned char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\v' || c == '\f'; };
    std::size_t start = 0;
    while (start < s.size() && is_space(static_cast<unsigned char>(s[start]))) ++start;
    std::size_t end = s.size();
    while (end > start && is_space(static_cast<unsigned char>(s[end - 1]))) --end;
    if (start > 0 || end < s.size()) {
      s = s.substr(start, end - start);
    }
  }

  std::string to_upper_copy(const std::string &s) {
    std::string out = s;
    for (char &c : out) {
      if (c >= 'a' && c <= 'z') c = static_cast<char>(c - ('a' - 'A'));
    }
    return out;
  }

  // http://stackoverflow.com/questions/2535284/how-can-i-hash-a-string-to-an-int-using-c
  unsigned long GetHashFromCharString(const char *str) {

    unsigned long hash = 5381;
    int c;

    while((c = *str++)) {
      hash = ((hash << 5) + hash) + c;
    }

    return hash;

  }

}
