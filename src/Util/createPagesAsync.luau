--!strict
--!optimize 2
-- xonae

-- types
export type Pages = {
    IsFinished: boolean,
    Cursor: string?,
    GetCurrentPage: (self: Pages) -> {any},
    AdvanceToNextPageAsync: (self: Pages) -> (),
}

export type FetchPage = (cursor: string?) -> ({any}, string?)

-- functions

--[[
    Creates Pages that get each page from `fetchAsync`. The first page starts at `cursor`.
    `fetchAsync` returns the items and the cursor of the next page, or nil on the last page.
    `hasCursor` adds the `Cursor` property. Key pages and data store pages have this property.
]]
local function createPagesAsync(fetchAsync: FetchPage, cursor: string?, hasCursor: boolean): Pages
    local items, nextCursor = fetchAsync(cursor)

    local pages: Pages
    pages = {
        IsFinished = nextCursor == nil,
        Cursor = if hasCursor then nextCursor or "" else nil,

        GetCurrentPage = function()
            return table.clone(items)
        end,

        AdvanceToNextPageAsync = function()
            if pages.IsFinished then
                error("No pages to advance to", 0)
            end

            items, nextCursor = fetchAsync(nextCursor)
            pages.IsFinished = nextCursor == nil

            if hasCursor then
                pages.Cursor = nextCursor or ""
            end
        end,
    }

    return pages
end

-- export
return createPagesAsync