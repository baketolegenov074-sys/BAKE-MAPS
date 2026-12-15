-- BAKE MAPS OSM import profile.
-- Only source-derived OSM objects are written to osm_import.
-- BAKE-owned data belongs in bake_data and is never touched here.

local function define(name, geometry)
    return osm2pgsql.define_table({
        name = name,
        schema = 'osm_import',
        ids = { type = 'any', id_column = 'osm_id', type_column = 'osm_type' },
        columns = {
            { column = 'tags', type = 'jsonb' },
            { column = 'name', type = 'text' },
            { column = 'geom', type = geometry },
        },
    })
end

local roads = define('roads', 'linestring')
local buildings = define('buildings', 'geometry')
local address_points = define('address_points', 'point')
local pois = define('pois', 'geometry')
local landuse = define('landuse', 'geometry')

local function has_address(tags)
    return tags['addr:housenumber'] ~= nil
        or tags['addr:street'] ~= nil
        or tags['addr:place'] ~= nil
end

local function is_poi(tags)
    return tags.amenity ~= nil
        or tags.shop ~= nil
        or tags.tourism ~= nil
        or tags.leisure ~= nil
        or tags.healthcare ~= nil
        or tags.office ~= nil
        or tags.emergency ~= nil
        or tags.public_transport ~= nil
        or tags.historic ~= nil
        or tags.man_made == 'water_well'
end

local function insert(target, object, geometry)
    if not geometry then return end
    target:insert({
        osm_id = object.id,
        osm_type = object.type:sub(1, 1):upper(),
        tags = object.tags,
        name = object.tags.name,
        geom = geometry,
    })
end

local function process_point(object)
    local tags = object.tags
    local point = object:as_point()
    if has_address(tags) then insert(address_points, object, point) end
    if is_poi(tags) then insert(pois, object, point) end
end

local function process_linear(object)
    local tags = object.tags
    if tags.highway ~= nil then
        insert(roads, object, object:as_linestring())
    end
    if tags.building ~= nil and tags.building ~= 'no' then
        insert(buildings, object, object:as_polygon())
    end
    if has_address(tags) then
        insert(buildings, object, object:as_polygon())
    end
    if is_poi(tags) then
        insert(pois, object, object:as_polygon())
    end
    if tags.landuse ~= nil or tags.natural ~= nil
        or tags.waterway == 'riverbank' then
        insert(landuse, object, object:as_polygon())
    end
end

function osm2pgsql.process_node(object)
    process_point(object)
end

function osm2pgsql.process_way(object)
    process_linear(object)
end

function osm2pgsql.process_relation(object)
    process_linear(object)
end
