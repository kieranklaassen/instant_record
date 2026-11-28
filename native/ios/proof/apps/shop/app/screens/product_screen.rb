class ProductScreen < InstantRecord::Native::Screen
  def body
    product = Product.find_by(id: param("id"))
    navigation title: "A product" do
      stack do
        text "Product screen of #{product ? product.name : "nothing"}"
        swift "PlaceView" do
          prop "name", "inside"
        end
        web "/reviews"
      end
    end
  end
end
