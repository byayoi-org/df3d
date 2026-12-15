#include "voxel_relief.hpp"
#include <iostream>
#include <vector>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

using namespace voxel;

template<class Value>
void read_exact(std::istream &input, Value *data, size_t count) {
    if (!input.read(reinterpret_cast<char *>(data), count * sizeof(Value)))
        throw std::runtime_error("truncated input");
}

template<class Value>
void write_data(const Value *data, size_t count) {
    if (count && !std::cout.write(reinterpret_cast<const char *>(data), count * sizeof(Value)))
        throw std::runtime_error("write failed");
}

Grid read_grid(bool pages) {
    Coord extent;
    read_exact(std::cin, extent.data(), extent.size());
    Grid input(extent);
    if (!pages) {
        read_exact(std::cin, input.samples.data(), input.samples.size());
    } else {
        uint32_t count;
        read_exact(std::cin, &count, 1);
        std::vector<uint8_t> payload;
        for (uint32_t page = 0; page < count; ++page) {
            Coord origin;
            uint32_t length;
            read_exact(std::cin, origin.data(), origin.size());
            read_exact(std::cin, &length, 1);
            payload.resize(length);
            read_exact(std::cin, payload.data(), length);
            input.insert(payload, origin);
        }
    }
    return input;
}

template<class Attribute>
void send(const Mesh &mesh, const std::vector<Attribute> &attributes) {
    require(mesh.indices.size() <= UINT32_MAX, "index count overflow");
    const uint32_t header[] = {uint32_t(mesh.vertices.size()), uint32_t(mesh.indices.size())};
    write_data(header, 2);
    write_data(mesh.vertices.data(), mesh.vertices.size());
    write_data(mesh.normals.data(), mesh.normals.size());
    write_data(attributes.data(), attributes.size());
    write_data(mesh.indices.data(), mesh.indices.size());
    std::cout.flush();
}

int main(int argc, char **argv) {
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    std::ios::sync_with_stdio(false);
    std::cin.tie(nullptr);
    try {
        const std::string mode = argc > 1 ? argv[1] : "";
        if (mode == "region") {
            const Grid grid = read_grid(true);
            write_data(grid.samples.data(), grid.samples.size());
        } else if (mode == "mesh" || mode == "mesh-wide" || mode == "terrain" || mode == "terrain-wide" || mode == "terrain-area" || mode == "terrain-area-wide" || mode == "field") {
            Grid grid = read_grid(false);
            if (mode.starts_with("terrain-area")) {
                grid.regions.resize(grid.samples.size());
                read_exact(std::cin, grid.regions.data(), grid.regions.size());
            }
            grid.prepare();
            if (mode != "field") {
                if (mode.starts_with("terrain")) {
                    // Retain special densities in the smoothing stencil. Only an ordinary
                    // inside endpoint owns a terrain quad; buildings use their own faces.
                    grid.owned.resize(grid.samples.size());
                    for (size_t i = 0; i < grid.samples.size(); ++i)
                        grid.owned[i] = (grid.samples[i] & 255) < 128;
                }
                const Mesh mesh = Surface(grid, mode.ends_with("-wide")).build();
                send(mesh, mesh.layers);
            } else {
                for (int depth = halo; depth < grid.size[2] - halo; ++depth)
                    for (int row = halo; row < grid.size[1] - halo; ++row)
                        for (int col = halo; col < grid.size[0] - halo; ++col) {
                            const float value = grid.scalar(grid.at(col, row, depth));
                            write_data(&value, 1);
                        }
            }
        } else throw std::runtime_error("unknown voxel operation");
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
