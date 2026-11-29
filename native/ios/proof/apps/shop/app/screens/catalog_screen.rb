class CatalogScreen < InstantRecord::Native::Screen
  def account
    name = param("account")
    name.length > 0 ? name : "anna"
  end

  def body
    navigation title: "Catalog" do
      list do
        text "Account #{account}"
        row id: "to-page", link: "page:/reviews" do
          text "To a page"
        end
        row id: "to-view", link: "swift:PlaceView", params: { "name" => "market" } do
          text "To a view"
        end
        Product.order(:name).each do |product|
          row id: "product-#{product.id}", link: "product", params: { "id" => product.id.to_s } do
            text product.name
          end
        end
      end
      toolbar do
        button "Add tea", action: "add", position: "trailing"
        button "Accounts", image: "person", position: "leading" do
          item "Anna", replace: "catalog", params: { "account" => "anna" }
          item "Ben", replace: "catalog", params: { "account" => "ben" }
          item "Tea in a sheet", sheet: "product", params: { "id" => "tea" }
        end
      end
    end
  end

  def perform(action, args, values)
    case action
    when "add" then Product.create!(name: "Tea of #{account}")
    end
  end
end
