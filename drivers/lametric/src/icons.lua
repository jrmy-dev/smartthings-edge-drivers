-- Emoji to LaMetric icon ids. The clock's font has no emoji, so a notification shows the first
-- emoji's icon instead. Ids come from the public catalog at developer.lametric.com/icons
-- ("a" animated, "i" static); an animated icon is used wherever one reads well at 8x8.
-- Keys are code points, so the source stays plain ASCII.

return {
  -- faces and hands
  [0x2764] = "a230",   -- red heart
  [0x2665] = "a230",   -- heart suit
  [0x1F60D] = "a16392", -- heart eyes
  [0x1F970] = "a16392", -- smiling face with hearts
  [0x1F600] = "a87",   -- grinning
  [0x1F601] = "a87",   -- beaming
  [0x1F603] = "a87",   -- grinning, big eyes
  [0x1F604] = "a87",   -- grinning, smiling eyes
  [0x1F642] = "a87",   -- slightly smiling
  [0x1F60A] = "a87",   -- smiling eyes
  [0x1F602] = "a1823", -- tears of joy
  [0x1F923] = "a1823", -- rolling on the floor laughing
  [0x1F606] = "a1823", -- squinting laugh
  [0x1F609] = "a3279", -- winking
  [0x1F622] = "a14795", -- crying
  [0x1F62D] = "a14795", -- loudly crying
  [0x1F641] = "a14801", -- slightly frowning
  [0x2639] = "a14801", -- frowning
  [0x1F61E] = "a14801", -- disappointed
  [0x1F620] = "a29193", -- angry
  [0x1F621] = "a29193", -- pouting
  [0x1F618] = "a12232", -- blowing a kiss
  [0x1F60E] = "a10618", -- sunglasses
  [0x1F634] = "a5711", -- sleeping
  [0x1F4A4] = "a4335", -- zzz
  [0x1F440] = "a5266", -- eyes
  [0x1F44D] = "a19340", -- thumbs up
  [0x1F44B] = "i109",  -- waving hand
  [0x1F476] = "a22993", -- baby
  [0x1F3C3] = "a32199", -- person running
  [0x1F385] = "a9526", -- Santa Claus
  [0x1F47B] = "a24058", -- ghost
  [0x1F480] = "a2772", -- skull
  [0x2620] = "a2772",  -- skull and crossbones

  -- status
  [0x2705] = "i4474",  -- check mark button
  [0x2714] = "i4474",  -- check mark
  [0x274C] = "a8544",  -- cross mark
  [0x2716] = "a8544",  -- multiplication sign
  [0x26A0] = "a24596", -- warning
  [0x1F6A8] = "a10675", -- police light
  [0x2757] = "a9335",  -- exclamation mark
  [0x2139] = "a9099",  -- information
  [0x2753] = "a44874", -- question mark
  [0x1F514] = "a5453", -- bell
  [0x2B50] = "i635",   -- star
  [0x1F31F] = "i635",  -- glowing star

  -- home
  [0x1F3E0] = "a12731", -- house
  [0x1F3E1] = "a12731", -- house with garden
  [0x1F6AA] = "a9766", -- door
  [0x1FA9F] = "a135",  -- window
  [0x1F512] = "i133",  -- locked
  [0x1F513] = "i133",  -- unlocked
  [0x1F511] = "i106",  -- key
  [0x1F4A1] = "a8699", -- light bulb
  [0x1F50C] = "a21256", -- electric plug
  [0x1F50B] = "a1095", -- battery
  [0x1FAAB] = "a1101", -- low battery
  [0x1F4F6] = "a2383", -- signal bars
  [0x1F4FA] = "a9575", -- television
  [0x1F50A] = "a9136", -- loud speaker
  [0x1F3B5] = "a17668", -- musical note
  [0x1F3B6] = "a17668", -- musical notes
  [0x1F6BF] = "a9840", -- shower
  [0x1F6C1] = "a9840", -- bathtub
  [0x1F6CF] = "a30188", -- bed
  [0x1F9FA] = "a9482", -- basket (laundry)
  [0x1F4E6] = "i5215", -- package
  [0x2709] = "i20907", -- envelope
  [0x1F4E7] = "i20907", -- e-mail
  [0x1F4E8] = "i20907", -- incoming envelope
  [0x1F4E9] = "i20907", -- envelope with arrow
  [0x1F4DE] = "a1232", -- telephone receiver
  [0x260E] = "a1232",  -- telephone
  [0x1F4F1] = "a1232", -- mobile phone
  [0x1F4F7] = "a7890", -- camera
  [0x1F4F8] = "a7890", -- camera with flash
  [0x1F4C5] = "a40731", -- calendar
  [0x1F4C6] = "a40731", -- tear-off calendar
  [0x23F0] = "a82",    -- alarm clock
  [0x23F3] = "a35196", -- hourglass not done
  [0x231B] = "a35196", -- hourglass done
  [0x23F1] = "a35196", -- stopwatch
  [0x1F6D2] = "a37034", -- shopping cart
  [0x1F48A] = "i44689", -- pill
  [0x1F4B6] = "a23390", -- euro banknote
  [0x1F4B5] = "a22281", -- dollar banknote
  [0x1F4B0] = "i23003", -- money bag

  -- weather
  [0x2600] = "a1246",  -- sun
  [0x1F324] = "a2286", -- sun behind small cloud
  [0x26C5] = "a2286",  -- sun behind cloud
  [0x1F325] = "a2286", -- sun behind large cloud
  [0x2601] = "a2283",  -- cloud
  [0x1F327] = "a72",   -- cloud with rain
  [0x2614] = "a72",    -- umbrella with rain
  [0x2744] = "a80",    -- snowflake
  [0x1F328] = "a80",   -- cloud with snow
  [0x26A1] = "a630",   -- high voltage
  [0x26C8] = "a11428", -- cloud with lightning and rain
  [0x1F329] = "a11428", -- cloud with lightning
  [0x1F319] = "a16310", -- crescent moon
  [0x1F308] = "a6880", -- rainbow
  [0x1F321] = "a2422", -- thermometer
  [0x1F4A7] = "a1167", -- droplet
  [0x1F525] = "a7756", -- fire
  [0x26C4] = "a25438", -- snowman without snow
  [0x2603] = "a25438", -- snowman

  -- nature, food, celebrations
  [0x1F436] = "a76",   -- dog face
  [0x1F415] = "a76",   -- dog
  [0x1F431] = "a6916", -- cat face
  [0x1F408] = "a6916", -- cat
  [0x1F331] = "a5282", -- seedling
  [0x1FAB4] = "a5282", -- potted plant
  [0x1F338] = "a4464", -- cherry blossom
  [0x1F33C] = "a4464", -- blossom
  [0x1F337] = "a4464", -- tulip
  [0x2615] = "a30129", -- hot beverage
  [0x1F355] = "a13878", -- pizza
  [0x1F37A] = "a5838", -- beer mug
  [0x1F37B] = "a5838", -- clinking beer mugs
  [0x1F377] = "i5448", -- wine glass
  [0x1F942] = "i5448", -- clinking glasses
  [0x1F382] = "a102",  -- birthday cake
  [0x1F381] = "a2176", -- wrapped gift
  [0x1F389] = "a2867", -- party popper
  [0x1F38A] = "a2867", -- confetti ball
  [0x1F386] = "a2867", -- fireworks
  [0x1F387] = "a2867", -- sparkler
  [0x1F384] = "a1782", -- Christmas tree
  [0x1F383] = "a14498", -- jack-o-lantern
  [0x26BD] = "a8627",  -- soccer ball
  [0x1F3AE] = "a4628", -- video game
  [0x1F697] = "a1545", -- automobile
  [0x1F699] = "a1545", -- sport utility vehicle
  [0x1F6B2] = "a1139", -- bicycle
  [0x2708] = "a2933",  -- airplane
  [0x1F680] = "a35531", -- rocket
}
