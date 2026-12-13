"""Adds the new TV Set / 90s Room strings to Nightfall's locale files (tab-indented JSON)."""
import json, sys, os, collections
ROOT = sys.argv[1]
KEYS = ["A tube TV around the main screen: Black, Silver or Wood.", "Time",
        "Evening, night or a rainy day in the 90s room.", "Lamp",
        "Switch the 90s room's ceiling lamp on or off.", "Sounds",
        "Quiet room sounds: room tone, rain, the tube's whine.", "CRT Corner",
        "A small portable TV around the second screen.", "Silver", "Wood", "Evening", "Night", "Rain",
        "Move closer for sharp text"]
T = {
 "af": ["'n Buis-TV om die hoofskerm: swart, silwer of hout.", "Tyd", "Aand, nag of 'n reënerige dag in die 90's-kamer.", "Lamp",
        "Skakel die 90's-kamer se plafonlamp aan of af.", "Klanke", "Stil kamerklanke: kamertoon, reën, die buis se gegier.", "CRT-hoek",
        "'n Klein draagbare TV om die tweede skerm.", "Silwer", "Hout", "Aand", "Nag", "Reën", "Kom nader vir skerp teks"],
 "cs": ["Obrazovkový televizor kolem hlavní obrazovky: černý, stříbrný nebo dřevěný.", "Čas", "Večer, noc nebo deštivý den v pokoji z 90. let.", "Lampa",
        "Zapne nebo vypne stropní lampu v pokoji z 90. let.", "Zvuky", "Tiché zvuky pokoje: šum, déšť, pískání obrazovky.", "Kout s CRT",
        "Malý přenosný televizor kolem druhé obrazovky.", "Stříbrný", "Dřevo", "Večer", "Noc", "Déšť", "Přibližte se pro ostrý text"],
 "da": ["Et billedrørs-tv om hovedskærmen: sort, sølv eller træ.", "Tid", "Aften, nat eller en regnvejrsdag i 90'er-værelset.", "Lampe",
        "Tænd eller sluk loftslampen i 90'er-værelset.", "Lyde", "Stille rumlyde: rumtone, regn, billedrørets piben.", "CRT-hjørne",
        "Et lille transportabelt tv om den anden skærm.", "Sølv", "Træ", "Aften", "Nat", "Regn", "Kom tættere på for skarp tekst"],
 "de": ["Ein Röhrenfernseher um den Hauptbildschirm: Schwarz, Silber oder Holz.", "Zeit", "Abend, Nacht oder Regentag im 90er-Zimmer.", "Lampe",
        "Deckenlampe im 90er-Zimmer ein- oder ausschalten.", "Geräusche", "Leise Raumgeräusche: Raumklang, Regen, das Pfeifen der Röhre.", "Röhren-Ecke",
        "Ein kleiner tragbarer Fernseher um den zweiten Bildschirm.", "Silber", "Holz", "Abend", "Nacht", "Regen", "Näher heran für scharfen Text"],
 "es": ["Una tele de tubo alrededor de la pantalla principal: negra, plateada o de madera.", "Hora", "Tarde, noche o día de lluvia en el cuarto de los 90.", "Lámpara",
        "Enciende o apaga la lámpara del techo del cuarto de los 90.", "Sonidos", "Sonidos suaves: ambiente, lluvia, el pitido del tubo.", "Rincón CRT",
        "Una pequeña tele portátil alrededor de la segunda pantalla.", "Plateado", "Madera", "Tarde", "Noche", "Lluvia", "Acércate para ver el texto nítido"],
 "fi": ["Kuvaputki-TV pääruudun ympärillä: musta, hopea tai puu.", "Aika", "Ilta, yö tai sadepäivä 90-luvun huoneessa.", "Lamppu",
        "Kytke 90-luvun huoneen kattolamppu päälle tai pois.", "Äänet", "Hiljaiset huoneäänet: taustahumina, sade, kuvaputken vinkuna.", "CRT-nurkka",
        "Pieni kannettava TV toisen ruudun ympärillä.", "Hopea", "Puu", "Ilta", "Yö", "Sade", "Tule lähemmäs, niin teksti on tarkka"],
 "fr": ["Une télé à tube autour de l'écran principal : noire, argentée ou en bois.", "Heure", "Soir, nuit ou jour de pluie dans la chambre années 90.", "Lampe",
        "Allume ou éteint le plafonnier de la chambre années 90.", "Sons", "Sons discrets : ambiance, pluie, sifflement du tube.", "Coin CRT",
        "Une petite télé portable autour du deuxième écran.", "Argent", "Bois", "Soir", "Nuit", "Pluie", "Rapprochez-vous pour un texte net"],
 "it": ["Un televisore a tubo intorno allo schermo principale: nero, argento o legno.", "Ora", "Sera, notte o giorno di pioggia nella camera anni '90.", "Lampada",
        "Accende o spegne la lampada a soffitto della camera anni '90.", "Suoni", "Suoni discreti: ambiente, pioggia, il fischio del tubo.", "Angolo CRT",
        "Un piccolo televisore portatile intorno al secondo schermo.", "Argento", "Legno", "Sera", "Notte", "Pioggia", "Avvicinati per un testo nitido"],
 "ja": ["メイン画面の周りにブラウン管テレビ：黒、シルバー、木目。", "時間帯", "90年代の部屋を夕方、夜、雨の日に。", "照明",
        "90年代の部屋の天井照明をオン／オフ。", "サウンド", "静かな部屋の音：環境音、雨、ブラウン管の高音。", "ブラウン管コーナー",
        "2番目の画面の周りに小型ポータブルテレビ。", "シルバー", "木目", "夕方", "夜", "雨", "近づくと文字がくっきり見えます"],
 "ko": ["메인 화면 주위에 브라운관 TV: 검정, 실버, 원목.", "시간대", "90년대 방을 저녁, 밤, 비 오는 날로.", "조명",
        "90년대 방의 천장 조명을 켜거나 끕니다.", "소리", "조용한 방 소리: 실내음, 빗소리, 브라운관 고음.", "브라운관 코너",
        "두 번째 화면 주위에 작은 휴대용 TV.", "실버", "원목", "저녁", "밤", "비", "더 가까이 가면 글자가 선명합니다"],
 "nb": ["En billedrør-TV rundt hovedskjermen: svart, sølv eller tre.", "Tid", "Kveld, natt eller en regnværsdag i 90-tallsrommet.", "Lampe",
        "Slå taklampen i 90-tallsrommet av eller på.", "Lyder", "Stille romlyder: romtone, regn, billedrørets piping.", "CRT-hjørne",
        "En liten bærbar TV rundt den andre skjermen.", "Sølv", "Tre", "Kveld", "Natt", "Regn", "Kom nærmere for skarp tekst"],
 "nl": ["Een beeldbuis-tv rond het hoofdscherm: zwart, zilver of hout.", "Tijd", "Avond, nacht of een regendag in de jaren 90-kamer.", "Lamp",
        "Zet de plafondlamp van de jaren 90-kamer aan of uit.", "Geluiden", "Zachte kamergeluiden: ruis, regen, het fluiten van de beeldbuis.", "CRT-hoek",
        "Een kleine draagbare tv rond het tweede scherm.", "Zilver", "Hout", "Avond", "Nacht", "Regen", "Kom dichterbij voor scherpe tekst"],
 "pl": ["Telewizor kineskopowy wokół głównego ekranu: czarny, srebrny lub drewniany.", "Pora", "Wieczór, noc lub deszczowy dzień w pokoju z lat 90.", "Lampa",
        "Włącza lub wyłącza lampę sufitową w pokoju z lat 90.", "Dźwięki", "Ciche dźwięki pokoju: szum, deszcz, pisk kineskopu.", "Kącik CRT",
        "Mały przenośny telewizor wokół drugiego ekranu.", "Srebrny", "Drewno", "Wieczór", "Noc", "Deszcz", "Podejdź bliżej, by tekst był ostry"],
 "pt_BR": ["Uma TV de tubo ao redor da tela principal: preta, prata ou madeira.", "Hora", "Fim de tarde, noite ou dia de chuva no quarto anos 90.", "Luminária",
        "Liga ou desliga a luminária de teto do quarto anos 90.", "Sons", "Sons suaves: ambiente, chuva, o chiado do tubo.", "Canto CRT",
        "Uma pequena TV portátil ao redor da segunda tela.", "Prata", "Madeira", "Fim de tarde", "Noite", "Chuva", "Chegue mais perto para texto nítido"],
 "ru": ["Кинескопный ТВ вокруг главного экрана: чёрный, серебристый, деревянный.", "Время", "Вечер, ночь или дождливый день в комнате 90-х.", "Лампа",
        "Включает или выключает потолочную лампу в комнате 90-х.", "Звуки", "Тихие звуки комнаты: фон, дождь, писк кинескопа.", "Уголок ЭЛТ",
        "Маленький переносной телевизор вокруг второго экрана.", "Серебристый", "Дерево", "Вечер", "Ночь", "Дождь", "Подойдите ближе для чёткого текста"],
 "sv": ["En bildrörs-tv runt huvudskärmen: svart, silver eller trä.", "Tid", "Kväll, natt eller en regnig dag i 90-talsrummet.", "Lampa",
        "Tänd eller släck taklampan i 90-talsrummet.", "Ljud", "Tysta rumsljud: rumston, regn, bildrörets pip.", "CRT-hörna",
        "En liten bärbar tv runt den andra skärmen.", "Silver", "Trä", "Kväll", "Natt", "Regn", "Kom närmare för skarp text"],
 "tr": ["Ana ekranın çevresinde tüplü TV: siyah, gümüş veya ahşap.", "Saat", "90'lar odasında akşam, gece veya yağmurlu bir gün.", "Lamba",
        "90'lar odasının tavan lambasını açar veya kapatır.", "Sesler", "Sessiz oda sesleri: ortam, yağmur, tüpün ince sesi.", "CRT köşesi",
        "İkinci ekranın çevresinde küçük portatif TV.", "Gümüş", "Ahşap", "Akşam", "Gece", "Yağmur", "Net yazı için yaklaşın"],
 "uk": ["Кінескопний ТБ навколо головного екрана: чорний, сріблястий, дерев'яний.", "Час", "Вечір, ніч або дощовий день у кімнаті 90-х.", "Лампа",
        "Вмикає або вимикає стельову лампу в кімнаті 90-х.", "Звуки", "Тихі звуки кімнати: фон, дощ, писк кінескопа.", "Куточок ЕПТ",
        "Маленький переносний телевізор навколо другого екрана.", "Сріблястий", "Дерево", "Вечір", "Ніч", "Дощ", "Підійдіть ближче для чіткого тексту"],
 "zh_CN": ["在主屏幕周围放一台显像管电视：黑色、银色或木纹。", "时段", "90 年代房间的傍晚、夜晚或雨天。", "灯",
        "打开或关闭 90 年代房间的吊灯。", "声音", "安静的房间声音：环境声、雨声、显像管的高频声。", "显像管角落",
        "在第二个屏幕周围放一台小型便携电视。", "银色", "木纹", "傍晚", "夜晚", "雨天", "靠近一点，文字更清晰"],
 "zh_TW": ["在主螢幕周圍放一台映像管電視：黑色、銀色或木紋。", "時段", "90 年代房間的傍晚、夜晚或雨天。", "燈",
        "開啟或關閉 90 年代房間的吊燈。", "聲音", "安靜的房間聲音：環境音、雨聲、映像管的高頻聲。", "映像管角落",
        "在第二個螢幕周圍放一台小型攜帶式電視。", "銀色", "木紋", "傍晚", "夜晚", "雨天", "靠近一點，文字更清晰"],
}
for code, vals in T.items():
    assert len(vals) == len(KEYS), code
    p = os.path.join(ROOT, f"{code}.json")
    d = json.load(open(p, encoding="utf-8"), object_pairs_hook=collections.OrderedDict)
    for k, v in zip(KEYS, vals):
        d[k] = v
    # the hint as the headset shows it: "<move closer>: <Settings> > <Sharp Distance>"
    d["Move closer for sharp text: Settings > Sharp Distance"] = f"{d['Move closer for sharp text']}: {d['Settings']} > {d['Sharp Distance']}"
    del d["Move closer for sharp text"]
    with open(p, "w", encoding="utf-8") as f:
        f.write(json.dumps(d, ensure_ascii=False, indent="\t") + "\n")
print("locales", len(T))
