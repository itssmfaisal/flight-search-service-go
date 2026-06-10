package sabre

import "encoding/json"

// Summary mirrors the parsed fields the PHP controller extracts from a
// Sabre groupedItineraryResponse payload.
type Summary struct {
	Version             interface{} `json:"version"`
	ItineraryCount      int         `json:"itinerary_count"`
	ReturnedItineraries int         `json:"returned_itineraries"`
	Schedules           int         `json:"schedules"`
	FareComponents      int         `json:"fare_components"`
	CheapestPrice       *float64    `json:"cheapest_price"`
	MostExpensivePrice  *float64    `json:"most_expensive_price"`
	Currency            *string     `json:"currency"`
}

// the subset of the response shape we care about.
type response struct {
	Grouped struct {
		Version    interface{} `json:"version"`
		Statistics struct {
			ItineraryCount int `json:"itineraryCount"`
		} `json:"statistics"`
		ScheduleDescs      []json.RawMessage `json:"scheduleDescs"`
		FareComponentDescs []json.RawMessage `json:"fareComponentDescs"`
		ItineraryGroups    []struct {
			Itineraries []itinerary `json:"itineraries"`
		} `json:"itineraryGroups"`
	} `json:"groupedItineraryResponse"`
}

type itinerary struct {
	PricingInformation []struct {
		Fare struct {
			TotalFare struct {
				TotalPrice float64 `json:"totalPrice"`
				Currency   string  `json:"currency"`
			} `json:"totalFare"`
		} `json:"fare"`
	} `json:"pricingInformation"`
}

// Parse extracts a Summary from a raw Sabre response body. A malformed or
// empty body yields a zero-value Summary rather than an error, matching the
// lenient null-coalescing behaviour of the PHP version.
func Parse(body []byte) Summary {
	var r response
	_ = json.Unmarshal(body, &r)

	g := r.Grouped

	var itineraries []itinerary
	if len(g.ItineraryGroups) > 0 {
		itineraries = g.ItineraryGroups[0].Itineraries
	}

	s := Summary{
		Version:             g.Version,
		ItineraryCount:      g.Statistics.ItineraryCount,
		ReturnedItineraries: len(itineraries),
		Schedules:           len(g.ScheduleDescs),
		FareComponents:      len(g.FareComponentDescs),
	}

	var prices []float64
	for _, it := range itineraries {
		if len(it.PricingInformation) == 0 {
			continue
		}
		fare := it.PricingInformation[0].Fare.TotalFare
		prices = append(prices, fare.TotalPrice)
		if s.Currency == nil && fare.Currency != "" {
			c := fare.Currency
			s.Currency = &c
		}
	}

	if len(prices) > 0 {
		min, max := prices[0], prices[0]
		for _, p := range prices[1:] {
			if p < min {
				min = p
			}
			if p > max {
				max = p
			}
		}
		s.CheapestPrice = &min
		s.MostExpensivePrice = &max
	}

	return s
}
