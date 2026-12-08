--[[
  MoodReader genre presets
  GENERADO por generateFontAndGenreTables.py: no lo edites a mano.

  size    : misma altura de x aparente en todas (9.5pt para una x del 51%).
            Condensadas +0.5. El popup NO aplica size: es orientativo.
  weight  : por el trazo fino: >=5% 0.4 | 4-5% 0.5 | 3.5-4% 0.6 | <3.5% 0.7.
            Horror y Dark Fantasy: 0.5 en las robustas.
  interlineado: base del genero; +0.05em si x >= 53%, -0.05em si x < 48%.
]]
local genres = {
  ["Fantasy"] = {
    description = "Serif calidas y clasicas, comodas en lectura larga.",
    fonts = "Literata Book, Palatino, Andada Pro, Bookerly, Faustina",
    presets = {
      { font = "Literata Book", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 5.6%
      { font = "Palatino", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 4.7%
      { font = "Andada Pro", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 50%, fino 5.0%
      { font = "Bookerly", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 6.8%
      { font = "Faustina", readability = "HIGH", size = 10, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 49%, fino 5.0%
    }
  },
  ["High Fantasy"] = {
    description = "Old style y transicionales de tono solemne.",
    fonts = "Libre Baskerville, Alegreya, IowanOldSt BT, Plantin MT Pro, Vollkorn",
    presets = {
      { font = "Libre Baskerville", readability = "HIGH", size = 9, weight = 0.5, line_spacing_percent = 113, line_spacing_em = 1.35 },  -- x 53%, fino 4.6%
      { font = "Alegreya", readability = "MEDIUM", size = 10.5, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 46%, fino 4.2%
      { font = "IowanOldSt BT", readability = "MEDIUM", size = 10, weight = 0.6, line_spacing_percent = 108, line_spacing_em = 1.3 },  -- x 48%, fino 3.9%
      { font = "Plantin MT Pro", readability = "MEDIUM", size = 11, weight = 0.6, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 45%, fino 3.6%
      { font = "Vollkorn", readability = "MEDIUM", size = 10.5, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 46%, fino 4.4%
    }
  },
  ["Dark Fantasy"] = {
    description = "Serif densas y slab, con peso en la pagina.",
    fonts = "Merriweather, Aleo, ChareInk7SPW, Vollkorn, Bitter Pro",
    presets = {
      { font = "Merriweather", readability = "HIGH", size = 8.5, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 56%, fino 5.3%
      { font = "Aleo", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 5.4%
      { font = "ChareInk7SPW", readability = "HIGH", size = 10, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 49%, fino 5.2%
      { font = "Vollkorn", readability = "MEDIUM", size = 10.5, weight = 0.5, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 46%, fino 4.4%
      { font = "Bitter Pro", readability = "HIGH", size = 9, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 53%, fino 5.9%
    }
  },
  ["Science Fiction"] = {
    description = "Limpias y tecnicas.",
    fonts = "IBM Plex Serif, Tiempos Text, Luciole, Sora, IBM Plex Sans",
    presets = {
      { font = "IBM Plex Serif", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 52%, fino 4.6%
      { font = "Tiempos Text", readability = "HIGH", size = 9, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 53%, fino 4.6%
      { font = "Luciole", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 54%, fino 8.8%
      { font = "Sora", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 53%, fino 7.2%
      { font = "IBM Plex Sans", readability = "MEDIUM", size = 9.5, weight = 0.4, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 52%, fino 6.0%
    }
  },
  ["Science Fantasy"] = {
    description = "Serif contemporaneas hechas para pantalla.",
    fonts = "Bookerly, Libron, Rakuten Serif, Scriptoria, Source Serif 4",
    presets = {
      { font = "Bookerly", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 6.8%
      { font = "Libron", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 53%, fino 6.7%
      { font = "Rakuten Serif", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 4.4%
      { font = "Scriptoria", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 5.6%
      { font = "Source Serif 4", readability = "MEDIUM", size = 10, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 48%, fino 4.2%
    }
  },
  ["Thriller"] = {
    description = "Directas y compactas, para leer rapido.",
    fonts = "PT Serif, Charter eBook, Noticia Text, Droid Serif, Lato",
    presets = {
      { font = "PT Serif", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 50%, fino 4.4%
      { font = "Charter eBook", readability = "MEDIUM", size = 10, weight = 0.5, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 48%, fino 4.2%
      { font = "Noticia Text", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 53%, fino 5.8%
      { font = "Droid Serif", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 54%, fino 5.0%
      { font = "Lato", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 51%, fino 5.5%
    }
  },
  ["Horror"] = {
    description = "Serif de contraste marcado y aire de libro antiguo.",
    fonts = "Lora, Spectral, Castoro, Brygada 1918, Constantia",
    presets = {
      { font = "Lora", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 108, line_spacing_em = 1.3 },  -- x 50%, fino 5.0%
      { font = "Spectral", readability = "MEDIUM", size = 11, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 45%, fino 4.6%
      { font = "Castoro", readability = "MEDIUM", size = 10, weight = 0.6, line_spacing_percent = 108, line_spacing_em = 1.3 },  -- x 48%, fino 3.9%
      { font = "Brygada 1918", readability = "MEDIUM", size = 10.5, weight = 0.6, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 46%, fino 3.5%
      { font = "Constantia", readability = "MEDIUM", size = 11, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 45%, fino 4.0%
    }
  },
  ["Historical Fantasy"] = {
    description = "Clasicas muy legibles.",
    fonts = "Palatino, Georgia, Libre Baskerville, Constantia, XCharter",
    presets = {
      { font = "Palatino", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 51%, fino 4.7%
      { font = "Georgia", readability = "HIGH", size = 10, weight = 0.4, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 49%, fino 5.1%
      { font = "Libre Baskerville", readability = "HIGH", size = 9, weight = 0.5, line_spacing_percent = 108, line_spacing_em = 1.3 },  -- x 53%, fino 4.6%
      { font = "Constantia", readability = "MEDIUM", size = 11, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 45%, fino 4.0%
      { font = "XCharter", readability = "MEDIUM", size = 10, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 48%, fino 4.2%
    }
  },
  ["Contemporary"] = {
    description = "Neutras y modernas.",
    fonts = "Bookerly, Literata Book, PT Serif, Libron, Charter eBook",
    presets = {
      { font = "Bookerly", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 6.8%
      { font = "Literata Book", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 5.6%
      { font = "PT Serif", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 50%, fino 4.4%
      { font = "Libron", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 53%, fino 6.7%
      { font = "Charter eBook", readability = "MEDIUM", size = 10, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 48%, fino 4.2%
    }
  },
  ["Non-Fiction"] = {
    description = "Claridad y estructura.",
    fonts = "IBM Plex Serif, Charter eBook, Tiempos Text, Source Serif 4, Atkinson Hyperlegible Next",
    presets = {
      { font = "IBM Plex Serif", readability = "HIGH", size = 9.5, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 52%, fino 4.6%
      { font = "Charter eBook", readability = "MEDIUM", size = 10, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 48%, fino 4.2%
      { font = "Tiempos Text", readability = "HIGH", size = 9, weight = 0.5, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 53%, fino 4.6%
      { font = "Source Serif 4", readability = "MEDIUM", size = 10, weight = 0.5, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 48%, fino 4.2%
      { font = "Atkinson Hyperlegible Next", readability = "MEDIUM", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 50%, fino 6.7%
    }
  },
  ["Dystopia"] = {
    description = "Austeras e industriales.",
    fonts = "Bitter Pro, PMN Caecilia LT, IBM Plex Sans, Roboto Condensed, Droid Serif",
    presets = {
      { font = "Bitter Pro", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 53%, fino 5.9%
      { font = "PMN Caecilia LT", readability = "MEDIUM", size = 9.5, weight = 0.4, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 52%, fino 6.9%
      { font = "IBM Plex Sans", readability = "MEDIUM", size = 9.5, weight = 0.4, line_spacing_percent = 96, line_spacing_em = 1.15 },  -- x 52%, fino 6.0%
      { font = "Roboto Condensed", readability = "MEDIUM", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 53%, fino 7.4%
      { font = "Droid Serif", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 54%, fino 5.0%
    }
  },
  ["Young Adult"] = {
    description = "Abiertas y amables.",
    fonts = "Bookerly, Noticia Text, APHont, Figtree, Atkinson Hyperlegible Next",
    presets = {
      { font = "Bookerly", readability = "HIGH", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 51%, fino 6.8%
      { font = "Noticia Text", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 53%, fino 5.8%
      { font = "APHont", readability = "HIGH", size = 9, weight = 0.4, line_spacing_percent = 104, line_spacing_em = 1.25 },  -- x 55%, fino 7.5%
      { font = "Figtree", readability = "MEDIUM", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 50%, fino 6.7%
      { font = "Atkinson Hyperlegible Next", readability = "MEDIUM", size = 9.5, weight = 0.4, line_spacing_percent = 100, line_spacing_em = 1.2 },  -- x 50%, fino 6.7%
    }
  },
}

-- Otros géneros de Calibre
local aliases = {
    ["Fantasy"] = { "Magic", "Magical Realism", "Paranormal", "Retellings" },
    ["Dark Fantasy"] = { "Urban Fantasy", "Dark" },
    ["Horror"] = { "Zombies" },
    ["Thriller"] = { "Mystery", "Crime", "Mystery Thriller", "Detective", "Legal", "Noir" },
    ["Science Fiction"] = { "Time Travel", "Robots", "Aliens", "Cyberpunk", "Speculative Fiction" },
    ["Science Fantasy"] = { "steam punk" },
    ["Dystopia"] = { "Post Apocalyptic" },
    ["Historical Fantasy"] = { "Historical Fiction", "Alternate History", "Historical", "War", "Classics", "19th Century", "Westerns" },
    ["Young Adult"] = { "Teen", "New Adult" },
    ["Contemporary"] = { "Humor", "Adult", "Novels", "Sports", "Short Stories", "Adventure", "Poetry", "Novella", "Japanese Literature", "Scandinavian Literature", "Drama", "Banned Books", "The United States Of America", "Literature", "Collections", "Subject", "Fiction", "American", "Russian Literature", "Cats" },
    ["Non-Fiction"] = { "Nonfiction", "Autobiography", "History", "True Crime", "Technology", "Biology" },
}
for base, names in pairs(aliases) do
    for _, name in ipairs(names) do
        genres[name] = genres[base]
    end
end

setmetatable(genres, { __index = function(t) return rawget(t, "Contemporary") end })

return genres
