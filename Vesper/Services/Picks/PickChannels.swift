import Foundation

/// The public channels Picks start from. The viewer removes and adds their own
/// on the Tune page.
enum PickChannels {
    static let starters: [PickChannel] = [
        // People building a life
        .init("UCtinbF-Q-fVthA0qrFQTgXQ", "Casey Neistat", .buildingALife,
              about: "A filmmaker turning ordinary days into films"),
        .init("UCrdWRLq10OHuy7HmSckV3Vg", "Nathaniel Drew", .buildingALife,
              about: "Somebody trying out different ways to live, and being honest about it"),
        .init("UCefxh9MfWURhoW4g7zXiTCQ", "Will Phillips", .buildingALife,
              about: "One person working out what they want to make"),
        .init("UCJ24N4O0bP7LGLBDvye7oCA", "Matt D’Avella", .buildingALife,
              about: "A filmmaker testing habits on themselves"),
        .init("UCvcEBQ0K3UsQ8bzWKHKQmbw", "struthless", .buildingALife,
              about: "An artist on making things and staying well"),
        .init("UCm325cMiw9B15xl22_gr6Dw", "Beau Miles", .buildingALife,
              about: "Small adventures taken completely seriously"),

        // Business and personal brand
        .init("UCwBHuh-snUhlVNUYabe87IQ", "Daniel Dalen", .business,
              about: "Building a name and a business in the open"),
        .init("UCamLstJyCa-t5gfZegxsFMw", "Colin and Samir", .business,
              about: "How people who make things turn it into a living"),
        .init("UChhw6DlKKTQ9mYSpTfXUYqA", "Starter Story", .business,
              about: "Founders showing how their small business really works"),
        .init("UCbzVRTkX3bzNZuBd9In4XyA", "Modern MBA", .business,
              about: "The full story of how a business rose or fell"),
        .init("UC4QZ_LsYcvcq7qOsOhpAX4A", "ColdFusion", .business,
              about: "The story behind a company or an invention"),

        // Design, film and photography
        .init("UC8WLg9gshrtZA1-swL5D9Kg", "Tim Gabe", .designAndFilm,
              about: "Why well-made products feel the way they do"),
        .init("UCgHJi_FdfoFGyRl_RYp361A", "Teo Crawford", .designAndFilm,
              about: "A photographer taking you along on the job"),
        .init("UCuHi4xQ11cXAaTqhOm_Ej8A", "Louis Moss", .designAndFilm,
              about: "Finding your own way of making films"),
        .init("UC5mPJA4y5G8Z6aNkY6AxgAw", "Van Neistat", .designAndFilm,
              about: "Hand-made films about making and fixing things"),
        .init("UC3DkFux8Iv-aYnTRWzwaiBA", "Peter McKinnon", .designAndFilm,
              about: "Photography and film from somebody who loves both"),
        .init("UCTsvuq1quT9ZC_-uac6dc4Q", "Faizal Westcott", .designAndFilm,
              about: "Street photography, on the street"),
        .init("UCAS6u29fObpCHYgHQCGaSUQ", "Paulie B", .designAndFilm,
              about: "A walk with a street photographer while they work"),
        .init("UCUyvQV2JsICeLZP4c_h40kA", "Thomas Flight", .designAndFilm,
              about: "A close look at why a film works"),
        .init("UCJkMlOu7faDgqh4PfzbpLdg", "Nerdwriter1", .designAndFilm,
              about: "One work of art, looked at properly"),
        .init("UCjFqcJQXGZ6T6sxyFB-5i6A", "Every Frame a Painting", .designAndFilm,
              about: "What the best filmmakers do with a camera"),

        // Solo trips and far-off places
        .init("UChmo6Y7Y0Oned_Y3FdonWzA", "Brigette Laurie", .soloTrips,
              about: "One person who decided to go, and went"),
        .init("UCvK4bOhULCpmLabd2pDMtnA", "Yes Theory", .soloTrips,
              about: "Saying yes to something uncomfortable, and what came of it"),
        .init("UCpnuadQ_w3r6f4Q_NRlqd-w", "Kraig Adams", .soloTrips,
              about: "Long walks alone, almost without a word"),
        .init("UCWEDG7x8e5jOG1iAjHhz3ng", "Harmen Hoek", .soloTrips,
              about: "Days alone on foot, with only the sound of the place"),
        .init("UCj7YznKvjMpXAXuzs9wWvtg", "Elina Osborne", .soloTrips,
              about: "Long trails, and what they do to a person"),
        .init("UCEIs9nkveW9WmYtsOcJBwTg", "Itchy Boots", .soloTrips,
              about: "Around the world alone on a motorcycle"),
        .init("UCDTINI9skkeZNY2ZXnBqIkQ", "Eva zu Beck", .soloTrips,
              about: "Far from anywhere, for a long time"),

        // Mysteries and true stories
        .init("UCRcgy6GzDeccI7dkbbBna3Q", "LEMMiNO", .mysteries,
              about: "A true story, researched for months"),
        .init("UCODHrzPMGbNv67e84WDZhQQ", "fern", .mysteries,
              about: "A true story, rebuilt scene by scene"),
        .init("UC9PIn6-XuRKZ5HmYeu46AIw", "Barely Sociable", .mysteries,
              about: "An unsolved case, followed as far as it goes"),
        .init("UCbWcXB0PoqOsAvAdfzWMf0w", "Fredrik Knudsen", .mysteries,
              about: "A strange true story, told without judging"),
        .init("UCtYKe7-XbaDjpUwcU5x0bLg", "neo", .mysteries,
              about: "Something everybody uses, and the story nobody knows"),

        // Documentaries
        .init("UC6n8I1UDTKP1IWjQMg6_TwA", "The B1M", .documentaries,
              about: "The people and plans behind the world’s biggest buildings"),
        .init("UCijcd0GR0fkxCAZwkiuWqtQ", "Free Documentary", .documentaries,
              about: "A full-length documentary"),
        .init("UCW39zufHfsuGgpLviKh297Q", "DW Documentary", .documentaries,
              about: "A full-length documentary by reporters who went there"),
        .init("UCZB6V9fUov0Mx_us3MWWILg", "People Make Games", .documentaries,
              about: "Reporting on the people behind games, not on the games"),
        .init("UC0fDG3byEcMtbOqPMymDNbw", "Noclip", .documentaries,
              about: "How a game was really made, told by the people who made it"),
        .init("UCdp4_l1vPmpN-gDbUwhaRUQ", "Branch Education", .documentaries,
              about: "What is inside the things around you"),
        .init("UCmGSJVG3mCRXVOP4yZrU1Dw", "Johnny Harris", .documentaries,
              about: "One question about the world, followed to its end"),
        .init("UC9RM-iSvTu1uPJb8X5yp3EQ", "Wendover Productions", .documentaries,
              about: "How the systems nobody sees keep the world moving"),
        .init("UC1ZBQ-F-yktYD4m5AzM6pww", "Mustard", .documentaries,
              about: "Forgotten machines, brought back to life"),

        // Talks that push you
        .init("UCAuUUnT6oDeKwE6v1NGQxug", "TED", .talks,
              about: "Somebody with one idea worth your time"),
        .init("UCGwuxdEeCf0TIA2RbPOj-8g", "Stanford Graduate School of Business", .talks,
              about: "People who built something, asked how"),
        .init("UCvQECJukTDE2i6aCoMnS-Vg", "Big Think", .talks,
              about: "Somebody who spent their life on one subject")
    ]

    /// Good channels that fit none of the themes.
    static let outside: [PickChannel] = [
        .init("UCj1VqrHhDte54oLgPG4xpuQ", "Stuff Made Here", .documentaries,
              about: "Somebody building a machine nobody asked for", isOutside: true),
        .init("UCHnyfMqiRRG1u-2MsSQLbXA", "Veritasium", .documentaries,
              about: "A surprising piece of science, explained properly", isOutside: true),
        .init("UC6107grRI4m0o2-emgoDnAA", "SmarterEveryDay", .documentaries,
              about: "An engineer who has to know how it works", isOutside: true),
        .init("UCMOqf8ab-42UUQIdVoKwjlQ", "Practical Engineering", .documentaries,
              about: "The engineering you walk past every day", isOutside: true),
        .init("UCsaGKqPZnGp_7N80hcHySGQ", "Tasting History", .stories,
              about: "An old recipe and the history that comes with it", isOutside: true),
        .init("UCAL3JXZSzSm8AlZyD3nQdBA", "Primitive Technology", .stories,
              about: "One person in the woods, making everything by hand", isOutside: true),
        .init("UCtUbO6rBht0daVIOGML3c8w", "Summoning Salt", .stories,
              about: "How a record was fought over for years", isOutside: true),
        .init("UC0intLFzLaudFG-xAvUEO-A", "Not Just Bikes", .stories,
              about: "Why some cities are nicer to live in than others", isOutside: true),
        .init("UCBa659QWEk1AI4Tg--mrJ2A", "Tom Scott", .stories,
              about: "An odd place or idea most people never hear of", isOutside: true)
    ]

    /// Channels whose list on YouTube is one series or never changes still
    /// belong here: Picks take older videos as well as new ones.
    static func channel(id: String, in state: PicksState) -> PickChannel? {
        state.addedChannels.first { $0.id == id }
            ?? starters.first { $0.id == id }
            ?? outside.first { $0.id == id }
    }
}

private extension PickTheme {
    /// Outside channels borrow a theme only to land in a row of the page.
    static let stories = PickTheme.mysteries
}
