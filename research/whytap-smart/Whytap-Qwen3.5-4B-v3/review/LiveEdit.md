# Непрерывный Edit на контрольных сессиях

Указан фактический текст после применения ответа модели декодером Swift. Если предыдущая правка не удалась, следующий шаг всё равно получает правильную версию. Вся сессия засчитывается только при совпадении каждого действия и текста. Так можно отличить ошибку на одном шаге от полной готовности цепочки.

Условные обозначения. ✓ означает точное совпадение. Стрелка ↵ обозначает перевод строки. Пустое поле при rejected означает, что декодер отклонил ответ.

## RU · fast · live-hold-ru-chairs

В зале восемь стульев, на террасе шесть.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Поменяй в зале восемь на | wait · В зале восемь стульев, на террасе шесть. | ✓ | ✓ |
| Поменяй в зале восемь на шесть. | edit · В зале шесть стульев, на террасе шесть. | rejected ·  | rejected ·  |
| Нет, давай всё-таки десять. | edit · В зале десять стульев, на террасе шесть. | rejected ·  | rejected ·  |
| Саш, ты сможешь привезти ещё пару складных? | append · В зале десять стульев, на террасе шесть. Саш, ты сможешь привезти ещё пару складных? | ✓ | ✓ |

## RU · smart · live-hold-ru-warehouse

Остатки проверяю через портал. Заказы смотрю через Прайм.

Vocab · StockFox, Прайм, Складик, TrackFlow

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Вместо портала напиши «Прайм». | edit · Остатки проверяю через Прайм. Заказы смотрю через Прайм. | rejected ·  | ✓ |
| Нет, лучше через | wait · Остатки проверяю через Прайм. Заказы смотрю через Прайм. | rejected ·  | ✓ |
| Нет, лучше через сток фокс. | edit · Остатки проверяю через StockFox. Заказы смотрю через Прайм. | rejected ·  | rejected ·  |
| В конце убери «через Прайм». | edit · Остатки проверяю через StockFox. Заказы смотрю. | rejected ·  | ✓ |

## RU · smart · live-hold-ru-cabin

Первый домик у реки. ↵ Второй домик у леса.

Vocab · Речник, Лесной, Мостик

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Во второй строке вместо «у леса» поставь | wait · Первый домик у реки. ↵ Второй домик у леса. | edit · Первый домик у реки. ↵ Второй домик у Мостика. | ✓ |
| Во второй строке вместо «у леса» поставь «у реки». | edit · Первый домик у реки. ↵ Второй домик у реки. | ✓ | ✓ |
| Ой, лучше у моста. | edit · Первый домик у реки. ↵ Второй домик у моста. | rejected ·  | ✓ |
| В первом домике замени «у реки» на «у пруда» и допиши | wait · Первый домик у реки. ↵ Второй домик у моста. | append · Первый домик у реки. ↵ Второй домик у моста. В первом домике замени «у реки» на «у пруда» и допиши | ✓ |
| В первом домике замени «у реки» на «у пруда» и допиши «Лен, какой тебе больше нравится?» | both · Первый домик у пруда. ↵ Второй домик у моста. Лен, какой тебе больше нравится? | ✓ | ✓ |

## EN · smart · live-hold-en-badges

Staff badges are blue. Guest badges are green.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Make the guest badges blue. | edit · Staff badges are blue. Guest badges are blue. | ✓ | ✓ |
| Actually, make them | wait · Staff badges are blue. Guest badges are blue. | rejected ·  | ✓ |
| Actually, make them amber. | edit · Staff badges are blue. Guest badges are amber. | rejected ·  | ✓ |
| Nina, can you check the proofs before lunch? | append · Staff badges are blue. Guest badges are amber. Nina, can you check the proofs before lunch? | ✓ | ✓ |

## EN · fast · live-hold-en-paywall

Route renewals through OneCart. ↵ Route refunds through RiverPay.

Vocab · RiverPay, DawnLedger, OneCart, MossBill

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Switch the renewal provider to | wait · Route renewals through OneCart. ↵ Route refunds through RiverPay. | ✓ | ✓ |
| Switch the renewal provider to river pay. | edit · Route renewals through RiverPay. ↵ Route refunds through RiverPay. | ✓ | ✓ |
| On second thought, go with moss bill. | edit · Route renewals through MossBill. ↵ Route refunds through RiverPay. | rejected ·  | rejected ·  |

## EN · fast · live-hold-en-sail

Ian has the red sail and Sam has the white one.

Vocab · Eon, SailPeak, RedWave

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Swap red for white and change | wait · Ian has the red sail and Sam has the white one. | ✓ | ✓ |
| Swap red for white and change Sam to Max. | edit · Ian has the white sail and Max has the white one. | ✓ | ✓ |
| No, make that Grace. | edit · Ian has the white sail and Grace has the white one. | ✓ | ✓ |
| Change Ian to Joel and add Can you bring the ropes? | both · Joel has the white sail and Grace has the white one. Can you bring the ropes? | ✓ | ✓ |

## ES · fast · live-hold-es-rehearsal

El ensayo del coro es el martes. El de la banda es el jueves.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Pon el ensayo de la banda el martes. | edit · El ensayo del coro es el martes. El de la banda es el martes. | rejected ·  | ✓ |
| No, mejor el | wait · El ensayo del coro es el martes. El de la banda es el martes. | ✓ | ✓ |
| No, mejor el sábado. | edit · El ensayo del coro es el martes. El de la banda es el sábado. | rejected ·  | rejected ·  |
| Celia, ¿te viene bien a las siete? | append · El ensayo del coro es el martes. El de la banda es el sábado. Celia, ¿te viene bien a las siete? | ✓ | ✓ |

## ES · smart · live-hold-es-shuttle

La ida la hacemos con SurBus y la vuelta con Vía Norte.

Vocab · RutaSol, SurBus, Vía Norte, CostaVan

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Cámbiame la empresa de la ida por | wait · La ida la hacemos con SurBus y la vuelta con Vía Norte. | ✓ | ✓ |
| Cámbiame la empresa de la ida por Vía Norte. | edit · La ida la hacemos con Vía Norte y la vuelta con Vía Norte. | edit · La ida la hacemos con RutaSol y la vuelta con Vía Norte. | ✓ |
| Espera, mejor con costa van. | edit · La ida la hacemos con CostaVan y la vuelta con Vía Norte. | rejected ·  | edit · La ida la hacemos con Vía Norte y la vuelta con CostaVan. |
| Quita lo de la vuelta. | edit · La ida la hacemos con CostaVan. | ✓ | ✓ |

## ES · smart · live-hold-es-produce

Alba trae las fresas. Inés trae el pan.

Vocab · AlbaNova, PanFino, MercadoVerde

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Sustituye a Alba por Irene y | wait · Alba trae las fresas. Inés trae el pan. | ✓ | ✓ |
| Sustituye a Alba por Irene y las fresas por las uvas. | edit · Irene trae las uvas. Inés trae el pan. | ✓ | ✓ |
| Perdón, las cerezas. | edit · Irene trae las cerezas. Inés trae el pan. | append · Irene trae las uvas. Inés trae el pan. Perdón, las cerezas. | ✓ |
| Inés, ¿puedes traer también servilletas? | append · Irene trae las cerezas. Inés trae el pan. Inés, ¿puedes traer también servilletas? | ✓ | ✓ |

## DE · smart · live-hold-de-floor

Die Praxis ist im zweiten Stock. Das Labor ist im dritten Stock.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Schreib beim Labor statt „im dritten Stock“ | wait · Die Praxis ist im zweiten Stock. Das Labor ist im dritten Stock. | rejected ·  | edit · Die Praxis ist im zweiten Stock. Das Labor ist im vierten Stock. |
| Schreib beim Labor statt „im dritten Stock“ bitte „im zweiten Stock“. | edit · Die Praxis ist im zweiten Stock. Das Labor ist im zweiten Stock. | ✓ | ✓ |
| Ach nein, doch im vierten. | edit · Die Praxis ist im zweiten Stock. Das Labor ist im vierten Stock. | rejected ·  | ✓ |
| Kannst du den Fahrstuhl für morgen reservieren? | append · Die Praxis ist im zweiten Stock. Das Labor ist im vierten Stock. Kannst du den Fahrstuhl für morgen reservieren? | ✓ | ✓ |

## DE · fast · live-hold-de-clipping

Fotos: AlpenBild ↵ Videos: FarbTopf

Vocab · FarbTopf, AlpenBild, LichtHafen, KameraTal

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Setz bei den Fotos auch Farbtopf ein. | edit · Fotos: FarbTopf ↵ Videos: FarbTopf | rejected ·  | edit · Fotos: AlpenBild, FarbTopf ↵ Videos: FarbTopf |
| Nein, nimm lieber | wait · Fotos: FarbTopf ↵ Videos: FarbTopf | rejected ·  | ✓ |
| Nein, nimm lieber licht hafen. | edit · Fotos: LichtHafen ↵ Videos: FarbTopf | rejected ·  | rejected ·  |

## DE · fast · live-hold-de-cards

Die kleine Karte kostet fünf Euro, die große Karte kostet sieben Euro.

Vocab · KartenGold, SiebenStern, FarbOrt

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Ändere den Preis der kleinen Karte auf | wait · Die kleine Karte kostet fünf Euro, die große Karte kostet sieben Euro. | ✓ | ✓ |
| Ändere den Preis der kleinen Karte auf sieben Euro. | edit · Die kleine Karte kostet sieben Euro, die große Karte kostet sieben Euro. | ✓ | ✓ |
| Nein, doch sechs. | edit · Die kleine Karte kostet sechs Euro, die große Karte kostet sieben Euro. | rejected ·  | edit · Die kleine Karte kostet sieben Euro, die große Karte kostet sechs Euro. |
| Ersetze große durch goldene und füge hinzu Bitte passend zahlen. | both · Die kleine Karte kostet sechs Euro, die goldene Karte kostet sieben Euro. Bitte passend zahlen. | ✓ | rejected ·  |

## FR · smart · live-hold-fr-dinner

Léa prend la truite. Hugo prend le poulet.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Pour Hugo, remplace le poulet par | wait · Léa prend la truite. Hugo prend le poulet. | rejected ·  | ✓ |
| Pour Hugo, remplace le poulet par la truite. | edit · Léa prend la truite. Hugo prend la truite. | rejected ·  | ✓ |
| Finalement, plutôt le risotto. | edit · Léa prend la truite. Hugo prend le risotto. | append · Léa prend la truite. Hugo prend la truite. Finalement, plutôt le risotto. | rejected ·  |
| Merci de prévenir la cuisine avant midi. | append · Léa prend la truite. Hugo prend le risotto. Merci de prévenir la cuisine avant midi. | ✓ | ✓ |

## FR · fast · live-hold-fr-permits

Les demandes passent par MairiePlus et les relances par AccèsPro.

Vocab · AccèsPro, MairiePlus, CitéLien, CapUrbain

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Mets aussi accès pro pour les demandes. | edit · Les demandes passent par AccèsPro et les relances par AccèsPro. | ✓ | ✓ |
| Non, passe plutôt par | wait · Les demandes passent par AccèsPro et les relances par AccèsPro. | ✓ | ✓ |
| Non, passe plutôt par cité lien. | edit · Les demandes passent par CitéLien et les relances par AccèsPro. | rejected ·  | edit · Les demandes passent par AccèsPro et les relances par CitéLien. |
| Remplace les relances par les rappels. | edit · Les demandes passent par CitéLien et les rappels par AccèsPro. | rejected ·  | ✓ |

## FR · smart · live-hold-fr-costume

La robe est en soie. ↵ La veste est en coton.

Vocab · CotonOr, Louise, SoieRare

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Change la matière de la robe, mets du coton. | edit · La robe est en coton. ↵ La veste est en coton. | rejected ·  | ✓ |
| Ah non, plutôt | wait · La robe est en coton. ↵ La veste est en coton. | rejected ·  | ✓ |
| Ah non, plutôt du lin. | edit · La robe est en lin. ↵ La veste est en coton. | rejected ·  | edit · La robe est en coton. ↵ La veste est en lin. |
| Pour la veste, mets du velours et ajoute | wait · La robe est en lin. ↵ La veste est en coton. | rejected ·  | ✓ |
| Pour la veste, mets du velours et ajoute « Tu peux essayer les deux. » | both · La robe est en lin. ↵ La veste est en velours. Tu peux essayer les deux. | ✓ | ✓ |

## PT · fast · live-hold-pt-flavors

O bolo da Bia é de coco e o da Lu é de limão.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Muda o sabor do bolo da Lu pra | wait · O bolo da Bia é de coco e o da Lu é de limão. | ✓ | ✓ |
| Muda o sabor do bolo da Lu pra coco. | edit · O bolo da Bia é de coco e o da Lu é de coco. | rejected ·  | ✓ |
| Não, melhor de cenoura. | edit · O bolo da Bia é de coco e o da Lu é de cenoura. | rejected ·  | ✓ |
| Bia, você pega os dois na saída? | append · O bolo da Bia é de coco e o da Lu é de cenoura. Bia, você pega os dois na saída? | ✓ | ✓ |

## PT · smart · live-hold-pt-shipping

No centro a entrega é pela RodaJá. No bairro é pela MotoLeve.

Vocab · MotoLeve, VaiLogo, RodaJá, RuaCerta

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Troca a transportadora do centro pela moto leve. | edit · No centro a entrega é pela MotoLeve. No bairro é pela MotoLeve. | ✓ | ✓ |
| Pensando bem, põe a | wait · No centro a entrega é pela MotoLeve. No bairro é pela MotoLeve. | rejected ·  | ✓ |
| Pensando bem, põe a rua certa. | edit · No centro a entrega é pela RuaCerta. No bairro é pela MotoLeve. | append · No centro a entrega é pela MotoLeve. No bairro é pela MotoLeve. Pensa bem, põe a rua certa. | append · No centro a entrega é pela MotoLeve. No bairro é pela MotoLeve. Pensando bem, põe a rua certa. |

## PT · fast · live-hold-pt-gigs

O palco de cima abre às oito. O de baixo abre às nove.

Vocab · SomBaixo, NoveLuas, CantoForte

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Coloca a abertura do palco de cima às | wait · O palco de cima abre às oito. O de baixo abre às nove. | rejected ·  | ✓ |
| Coloca a abertura do palco de cima às nove. | edit · O palco de cima abre às nove. O de baixo abre às nove. | ✓ | ✓ |
| Não, põe às dez mesmo. | edit · O palco de cima abre às dez. O de baixo abre às nove. | rejected ·  | ✓ |
| Muda nove pra sete e acrescenta Rafa, confere o som pra mim. | both · O palco de cima abre às dez. O de baixo abre às sete. Rafa, confere o som pra mim. | both · O palco de cima abre às sete. O de baixo abre às nove. Rafa, confere o som pra mim. | both · O palco de cima abre às sete. O de baixo abre às nove. Rafa, confere o som pra mim. |

## RU · smart · contrast-live-ru-label

На банке напечатано «Вишня». Цена за штуку — 90 рублей.

Vocab · Денис, МягкийДом, ТканьПлюс

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| В кавычках вместо вишни напиши черешня. | edit · На банке напечатано «Черешня». Цена за штуку — 90 рублей. | ✓ | ✓ |
| Вот так лучше, эту правку не отменяй. | none · На банке напечатано «Черешня». Цена за штуку — 90 рублей. | ✓ | ✓ |
| А цену поменяй на сто и в конце допиши | wait · На банке напечатано «Черешня». Цена за штуку — 90 рублей. | ✓ | ✓ |
| А цену поменяй на сто и в конце допиши Ну, забрать можно завтра. | both · На банке напечатано «Черешня». Цена за штуку — 100 рублей. Забрать можно завтра. | both · На банке напечатано «Черешня». Цена за штуку — 100 рублей. Ну, забрать можно завтра. | ✓ |

## RU · fast · contrast-live-ru-chair

Я посмотрел фото кресла.

Vocab · Денис, МягкийДом, ТканьПлюс

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Кресло замени на диван, сохрани падеж. | edit · Я посмотрел фото дивана. | ✓ | ✓ |
| Вот так лучше, Денис. Обивку не трогай, мне этот цвет нравится. | append · Я посмотрел фото дивана. Вот так лучше, Денис. Обивку не трогай, мне этот цвет нравится. | ✓ | ✓ |
| В последней фразе поменяй цвет на оттенок. | edit · Я посмотрел фото дивана. Вот так лучше, Денис. Обивку не трогай, мне этот оттенок нравится. | ✓ | ✓ |

## EN · fast · contrast-live-en-outing

The walk ends at the gate. Bring a jacket.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Change the end point to | wait · The walk ends at the gate. Bring a jacket. | ✓ | ✓ |
| Change the end point to the fountain. | edit · The walk ends at the fountain. Bring a jacket. | rejected ·  | ✓ |
| Much better. Keep that wording. | none · The walk ends at the fountain. Bring a jacket. | ✓ | ✓ |
| Actually, put north before fountain. | edit · The walk ends at the north fountain. Bring a jacket. | ✓ | ✓ |

## EN · smart · contrast-live-en-screen

I saw the new sign on my phone.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Replace phone with laptop. | edit · I saw the new sign on my laptop. | rejected ·  | ✓ |
| Much better, Rae. You can, um, send this version to the printer. | append · I saw the new sign on my laptop. Much better, Rae. You can send this version to the printer. | append · I saw the new sign on my laptop. Much better, Rae. You can, um, send this version to the printer. | append · I saw the new sign on my laptop. Much better, Rae. You can, um, send this version to the printer. |
| Change printer to print shop and add I’ll cover the cost. | both · I saw the new sign on my laptop. Much better, Rae. You can send this version to the print shop. I’ll cover the cost. | ✓ | ✓ |
| Say half the cost instead of the cost. | edit · I saw the new sign on my laptop. Much better, Rae. You can send this version to the print shop. I’ll cover half the cost. | rejected ·  | ✓ |

## ES · fast · contrast-live-es-market

Vendo una lámpara de pie por treinta euros.

Vocab · Violeta, RosaMar, FloraSur

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Pon veinte en lugar de treinta. | edit · Vendo una lámpara de pie por veinte euros. | rejected ·  | ✓ |
| Así me gusta más, no retoques la frase. | none · Vendo una lámpara de pie por veinte euros. | ✓ | ✓ |
| Cambia veinte por quince y añade Solo recogida en mano. | both · Vendo una lámpara de pie por quince euros. Solo recogida en mano. | ✓ | ✓ |

## ES · smart · contrast-live-es-flower

Acabo de ver el ramo que preparaste para mi tía.

Vocab · Violeta, RosaMar, FloraSur

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| No es para mi tía, es para mi abuela. | edit · Acabo de ver el ramo que preparaste para mi abuela. | ✓ | ✓ |
| Así me gusta más, Violeta. ¿Me lo traes esta tarde? | append · Acabo de ver el ramo que preparaste para mi abuela. Así me gusta más, Violeta. ¿Me lo traes esta tarde? | ✓ | ✓ |
| Cambia esta tarde por | wait · Acabo de ver el ramo que preparaste para mi abuela. Así me gusta más, Violeta. ¿Me lo traes esta tarde? | ✓ | ✓ |
| Cambia esta tarde por mañana a mediodía. | edit · Acabo de ver el ramo que preparaste para mi abuela. Así me gusta más, Violeta. ¿Me lo traes mañana a mediodía? | ✓ | ✓ |

## DE · smart · contrast-live-de-letter

Die Bescheinigung geht per Fax an die Schule.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Ersetz Fax durch Post. | edit · Die Bescheinigung geht per Post an die Schule. | ✓ | ✓ |
| So passt es, an dem Satz bitte nichts mehr drehen. | none · Die Bescheinigung geht per Post an die Schule. | ✓ | ✓ |
| Eine Kleinigkeit noch, schreib Musikschule statt Schule. | edit · Die Bescheinigung geht per Post an die Musikschule. | rejected ·  | ✓ |

## DE · fast · contrast-live-de-wall

Das Bild hängt jetzt über der Kommode.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Statt über der Kommode schreib | wait · Das Bild hängt jetzt über der Kommode. | rejected ·  | ✓ |
| Statt über der Kommode schreib über dem Sofa. | edit · Das Bild hängt jetzt über dem Sofa. | ✓ | ✓ |
| So passt es, Tom. Danke fürs Aufhängen. | append · Das Bild hängt jetzt über dem Sofa. So passt es, Tom. Danke fürs Aufhängen. | ✓ | ✓ |
| Ersetze Bild durch Poster und schreib dahinter Ich bringe dir die Leiter zurück. | both · Das Poster hängt jetzt über dem Sofa. So passt es, Tom. Danke fürs Aufhängen. Ich bringe dir die Leiter zurück. | ✓ | ✓ |

## FR · fast · contrast-live-fr-notice

Le guichet ferme à midi pendant les vacances.

Vocab · Zoé, AtelierLin, RobeFil

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Mets treize heures à la place de midi. | edit · Le guichet ferme à treize heures pendant les vacances. | rejected ·  | ✓ |
| Là, ça me va, garde la phrase telle quelle. | none · Le guichet ferme à treize heures pendant les vacances. | ✓ | ✓ |
| En fait, au lieu de vacances mets | wait · Le guichet ferme à treize heures pendant les vacances. | ✓ | ✓ |
| En fait, au lieu de vacances mets travaux. | edit · Le guichet ferme à treize heures pendant les travaux. | ✓ | ✓ |

## FR · smart · contrast-live-fr-outfit

J’ai vu la photo de la chemise.

Vocab · Zoé, AtelierLin, RobeFil

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Remplace la chemise par la veste. | edit · J’ai vu la photo de la veste. | ✓ | ✓ |
| Là, ça me va, Zoé. Tu peux coudre les boutons. | append · J’ai vu la photo de la veste. Là, ça me va, Zoé. Tu peux coudre les boutons. | ✓ | ✓ |
| Remplace les boutons par les boutons noirs et ajoute Je passerai lundi. | both · J’ai vu la photo de la veste. Là, ça me va, Zoé. Tu peux coudre les boutons noirs. Je passerai lundi. | ✓ | ✓ |
| Plutôt mercredi. | edit · J’ai vu la photo de la veste. Là, ça me va, Zoé. Tu peux coudre les boutons noirs. Je passerai mercredi. | ✓ | ✓ |

## PT · smart · contrast-live-pt-pudding

O pudim rende oito fatias.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Troca oito por dez. | edit · O pudim rende dez fatias. | rejected ·  | ✓ |
| Desse jeito ficou melhor, mantém essa correção. | none · O pudim rende dez fatias. | ✓ | ✓ |
| Agora troca fatias por porções e acrescenta | wait · O pudim rende dez fatias. | ✓ | ✓ |
| Agora troca fatias por porções e acrescenta É, sirva gelado. | both · O pudim rende dez porções. Sirva gelado. | both · O pudim rende dez porções. É, sirva gelado. | ✓ |

## PT · fast · contrast-live-pt-ribbons

Vi a foto das lembrancinhas da festa.

| Новая речь | Цель | Edit v1 | Edit v3 |
|---|---|---|---|
| Em vez de festa coloca formatura. | edit · Vi a foto das lembrancinhas da formatura. | rejected ·  | ✓ |
| Desse jeito ficou melhor, Lia. Pode amarrar as fitas azuis. | append · Vi a foto das lembrancinhas da formatura. Desse jeito ficou melhor, Lia. Pode amarrar as fitas azuis. | ✓ | ✓ |
| Não, no lugar de azuis escreve verdes. | edit · Vi a foto das lembrancinhas da formatura. Desse jeito ficou melhor, Lia. Pode amarrar as fitas verdes. | rejected ·  | ✓ |
