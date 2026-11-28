class ProductsController < ApplicationController
  extend InstantRecord::RuntimeScoped

  browser_only do
    skip_forgery_protection
  end

  def index
    @products = Product.order(:name)
  end

  def show
    @product = Product.find(params[:id])
  end

  def create
    Product.create!(name: params[:name])
    redirect_to root_path
  end
end
