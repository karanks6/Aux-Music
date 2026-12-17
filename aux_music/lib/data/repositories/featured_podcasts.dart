import '../models/podcast.dart';

// Public publisher feeds for the featured shows. Opening a known show does
// not require a directory search. Use feed URLs as subscription identifiers.
const _shows = [
  (
    title: "Prakhar Ke Pravachan",
    author: "Prakhar Gupta",
    feed: "https://anchor.fm/s/f6473eec/podcast/rss",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts116/v4/22/db/1b/22db1b88-eeea-34ce-cadd-5305fafab81e/mza_9924871108382433028.jpg/100x100bb.jpg",
  ),
  (
    title: "The Ranveer Show",
    author: "BeerBiceps aka Ranveer Allahbadia",
    feed: "https://feeds.simplecast.com/7PWFZi_d",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts116/v4/58/6e/a9/586ea984-3bf8-302e-a8fd-2e7b002044d2/mza_2944927475341717105.jpg/100x100bb.jpg",
  ),
  (
    title: "Figuring Out with Raj Shamani",
    author: "Raj Shamani",
    feed: "https://anchor.fm/s/f5347ab0/podcast/rss",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts221/v4/ac/b7/69/acb7697a-0498-e018-94f4-75872cad4ee3/mza_8461661662976620520.jpg/100x100bb.jpg",
  ),
  (
    title: "WTF is with Nikhil Kamath",
    author: "Nikhil Kamath",
    feed: "https://feeds.hubhopper.com/664690fdea0d7a6f61a052da119934d3.rss",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts211/v4/ea/92/bc/ea92bcc1-d79e-b780-c431-be689efa819f/mza_6575857123336925418.jpeg/100x100bb.jpg",
  ),
  (
    title: "The Joe Rogan Experience",
    author: "Joe Rogan",
    feed: "https://feeds.megaphone.fm/GLT1412515089",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts211/v4/d8/97/bf/d897bfdd-73ea-6a4e-5c3e-02ab30707f2b/mza_8607972238001778397.jpg/100x100bb.jpg",
  ),
  (
    title: "The BarberShop with Shantanu",
    author: "The BarberShop with Shantanu",
    feed: "https://media.rss.com/thebarbershopwithshantanu/feed.xml",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts211/v4/68/9f/78/689f785f-ea8d-a84d-a1eb-272393909ed0/mza_11861961674165865015.png/100x100bb.jpg",
  ),
  (
    title: "Bollywood Besharams",
    author: "BollywoodBesharams",
    feed: "https://anchor.fm/s/1067cac0c/podcast/rss",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts122/v4/a0/26/ce/a026ce95-fe97-0321-e4ff-45748269e173/mza_159500403520151449.jpg/100x100bb.jpg",
  ),
  (
    title: "Khandaan- A Bollywood Podcast",
    author: "The Khandaan Podcast",
    feed: "https://feeds.megaphone.fm/ISP4190320966",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts221/v4/bc/70/25/bc70258f-2d2a-e2d5-1ed6-accc1a24c703/mza_4971090422180513117.jpg/100x100bb.jpg",
  ),
  (
    title: "Mahabharat - The Complete Saga",
    author: "Anupam Tiwari",
    feed: "https://anchor.fm/s/10b9ff4f0/podcast/rss",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts211/v4/0f/e6/4d/0fe64df1-f028-5ecc-f7a3-54e176013b7e/mza_14930603004587246814.jpg/100x100bb.jpg",
  ),
  (
    title: "Jaani Ki Kahaani",
    author: "Jaani Ki Kahaani",
    feed: "https://anchor.fm/s/fb3c4924/podcast/rss",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts221/v4/a6/eb/04/a6eb04f0-67f5-b200-3391-6b50d08e596b/mza_17206817588988024987.jpg/100x100bb.jpg",
  ),
  (
    title: "Big Story Hindi",
    author: "The Quint",
    feed: "https://feeds.megaphone.fm/ISP2247765054",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts211/v4/bf/58/78/bf58787a-6d04-29fc-9ff3-2a40a55598e3/mza_889862484479472581.jpg/100x100bb.jpg",
  ),
  (
    title: "The Ranveer Show हिंदी",
    author: "BeerBiceps",
    feed: "https://anchor.fm/s/f5d53400/podcast/rss",
    artwork: "https://is1-ssl.mzstatic.com/image/thumb/Podcasts122/v4/85/0f/b1/850fb175-b567-dd00-59c1-f1160724d494/mza_11559786574812814174.jpg/100x100bb.jpg",
  ),
];

final featuredPodcasts = [
  for (final show in _shows)
    Podcast(id: show.feed, feedUrl: show.feed, title: show.title,
        author: show.author, artworkUrl: show.artwork, description: ''),
];
